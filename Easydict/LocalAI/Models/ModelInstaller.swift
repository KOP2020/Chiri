import CryptoKit
import Darwin
import Foundation
import os

// MARK: - ModelInstaller

/// Verifies a staged copy before making it visible to a running translator.
/// Only the four pinned files can be written, even for a user-selected import.
struct ModelInstaller: Sendable {
    // MARK: Lifecycle

    init(directory: URL = LocalModelFiles.directory) {
        self.directory = directory
    }

    // MARK: Internal

    typealias Model = LocalModelFiles.File
    typealias Reporter = @Sendable (Int64) -> ()

    enum State {
        case missing, unchecked, verified, invalid
    }

    /// A warm worker must still be using the exact files that passed verification at launch.
    struct VerifiedFiles: Sendable {
        let identities: [URL: LocalModelFiles.Identity]

        var isCurrent: Bool {
            identities.allSatisfy { LocalModelFiles.Identity(at: $0.key) == $0.value }
        }
    }

    enum Failure: LocalizedError {
        case invalid(String), unknown, download

        // MARK: Internal

        var errorDescription: String? {
            switch self {
            case let .invalid(file):
                "\(file) · " + String(
                    localized: "local_models.invalid",
                    defaultValue: "File verification failed. Download the model again."
                )
            case .unknown:
                String(
                    localized: "local_models.unknown",
                    defaultValue: "Choose the original GGUF and ONNX files with their original names."
                )
            case .download:
                String(
                    localized: "local_models.network_error",
                    defaultValue: "Download failed. Check your connection or import the files."
                )
            }
        }
    }

    /// Only complete ranges survive interruption. A partial file is never eligible for inference.
    struct DownloadFile {
        // MARK: Lifecycle

        init(for model: Model, in directory: URL) throws {
            let url = Self.url(for: model, in: directory)
            let flags = O_CREAT | O_RDWR | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC
            let descriptor = open(url.path, flags, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do {
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == geteuid(), info.st_nlink == 1 else { throw Failure.download }
                let bytes = info.st_size
                let boundary = bytes > model.bytes ? 0 : bytes - (bytes % Self.chunkSize)
                let offset = bytes == model.bytes ? bytes : boundary
                if offset != bytes { try handle.truncate(atOffset: UInt64(offset)) }
                try handle.seek(toOffset: UInt64(offset))
                self.offset = offset
                self.handle = handle
                self.url = url
            } catch {
                try? handle.close()
                throw error
            }
        }

        // MARK: Internal

        static let chunkSize: Int64 = 16 * 1024 * 1024

        let offset: Int64
        let handle: FileHandle
        let url: URL

        static func url(for model: Model, in directory: URL) -> URL {
            directory.appendingPathComponent(".\(model.digest).partial")
        }
    }

    let directory: URL

    static func receivedBytes(_ response: HTTPURLResponse, range: Range<Int64>, total: Int64) throws -> Int64 {
        if response.statusCode == 200, range.lowerBound == 0 { return total }
        let header = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(total)"
        guard response.statusCode == 206, response.value(forHTTPHeaderField: "Content-Range") == header else {
            throw Failure.download
        }
        return range.upperBound - range.lowerBound
    }

    static func digest(_ url: URL, progress: Reporter) async throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var sha = SHA256()
        var total: Int64 = 0
        try readChunks(input) { bytes in
            sha.update(data: bytes)
            total += Int64(bytes.count)
            progress(total)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func state(of model: Model) -> State {
        let url = directory.appendingPathComponent(model.rawValue)
        guard let identity = model.identity(at: url) else { return .missing }
        guard let record = checks.withLock({ $0[model] }), record.identity == identity else { return .unchecked }
        return record.digest == model.digest ? .verified : .invalid
    }

    /// Manual verification always reads the file, even after a previous successful check.
    func verify(_ model: Model, progress: Reporter) async throws {
        let url = directory.appendingPathComponent(model.rawValue)
        let record = try await inspect(model, at: url, progress: progress)
        checks.withLock { $0[model] = record }
        guard record.digest == model.digest else { throw Failure.invalid(model.rawValue) }
    }

    @discardableResult
    func verifyForUse(_ models: [Model]) async throws -> VerifiedFiles {
        for model in models {
            try Task.checkCancellation()
            switch state(of: model) {
            case .verified: continue
            case .unchecked: try await verify(model) { _ in }
            case .invalid, .missing: throw Failure.invalid(model.rawValue)
            }
        }
        // A file checked first can change while the OCR projector is being hashed.
        var identities: [URL: LocalModelFiles.Identity] = [:]
        for model in models {
            let url = directory.appendingPathComponent(model.rawValue)
            guard let check = checks.withLock({ $0[model] }), check.digest == model.digest,
                  check.identity == model.identity(at: url) else { throw Failure.invalid(model.rawValue) }
            identities[url] = check.identity
        }
        return VerifiedFiles(identities: identities)
    }

    func install(_ model: Model, from source: URL?, progress: @escaping Reporter) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Verify in isolation on the destination volume so promotion is an atomic rename.
        let temporary = try fileManager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: directory, create: true
        )
        defer { try? fileManager.removeItem(at: temporary) }
        let staging = temporary.appendingPathComponent(model.rawValue)
        if let source {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            guard model.identity(at: source) != nil else { throw Failure.invalid(model.rawValue) }
            try fileManager.copyItem(at: source, to: staging)
        } else {
            try await download(model, to: staging, progress: progress)
        }
        try Task.checkCancellation()
        let base = source == nil ? model.bytes : 0
        let record = try await inspect(model, at: staging) { progress(base + $0) }
        guard record.digest == model.digest else { throw Failure.invalid(model.rawValue) }
        try Task.checkCancellation()
        let destination = directory.appendingPathComponent(model.rawValue)
        guard rename(staging.path, destination.path) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard let moved = model.identity(at: destination), moved.matchesMovedFile(record.identity) else {
            throw Failure.invalid(model.rawValue)
        }
        checks.withLock { $0[model] = Check(identity: moved, digest: record.digest) }
        if source != nil {
            // A successful offline import supersedes an interrupted download.
            let partial = DownloadFile.url(for: model, in: directory)
            if LocalModelFiles.Identity(at: partial) != nil { try? fileManager.removeItem(at: partial) }
        }
    }

    // MARK: Private

    private struct Check: Sendable {
        let identity: LocalModelFiles.Identity
        let digest: String
    }

    /// The UI and both worker types share checks only for this installer's directory.
    private let checks = OSAllocatedUnfairLock<[Model: Check]>(initialState: [:])

    /// FileHandle can autorelease NSData on a long-running task. Drain it per chunk so
    /// first-use verification and full-file transfers do not retain a second copy of the model.
    private static func readChunks(_ input: FileHandle, consume: (Data) throws -> ()) throws {
        while true {
            try Task.checkCancellation()
            let finished = try autoreleasepool {
                guard let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else { return true }
                try consume(chunk)
                return false
            }
            if finished { return }
        }
    }

    private func download(_ model: Model, to staging: URL, progress: @escaping Reporter) async throws {
        let partial = try DownloadFile(for: model, in: directory)
        let output = partial.handle
        defer { try? output.close() }
        var offset = partial.offset
        progress(offset)
        while offset < model.bytes {
            try Task.checkCancellation()
            let range = offset ..< min(offset + DownloadFile.chunkSize, model.bytes)
            var request = URLRequest(url: model.remote)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue("bytes=\(offset)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            let observer = ModelDownloadProgress { [offset] in progress(offset + $0) }
            let (file, response) = try await fetch(request, observer: observer)
            defer { try? FileManager.default.removeItem(at: file) }
            let expected = try Self.receivedBytes(response, range: range, total: model.bytes)
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            guard try input.seekToEnd() == expected else { throw Failure.download }
            try input.seek(toOffset: 0)
            try Self.readChunks(input) { data in
                try output.write(contentsOf: data)
                offset += Int64(data.count)
            }
            guard offset == range.lowerBound + expected else { throw Failure.download }
            progress(offset)
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: partial.url, to: staging)
    }

    /// Each signed CDN redirect gets a fresh connection on retry.
    private func fetch(
        _ request: URLRequest, observer: ModelDownloadProgress
    ) async throws
        -> (URL, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 6 * 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        for attempt in 0 ... 3 {
            if attempt > 0 { try await Task.sleep(for: .seconds(attempt * 2)) }
            try Task.checkCancellation()
            do {
                let session = URLSession(configuration: config)
                defer { session.invalidateAndCancel() }
                var transfer = request
                if !attempt.isMultiple(of: 2) {
                    transfer.url = request.url?.appending(queryItems: [URLQueryItem(name: "download", value: "true")])
                }
                let (file, response) = try await session.download(for: transfer, delegate: observer)
                guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
                    try? FileManager.default.removeItem(at: file)
                    throw Failure.download
                }
                if [408, 429, 500, 502, 503, 504].contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                return (file, http)
            } catch let error as URLError where [
                .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed,
            ].contains(error.code) {
                continue
            }
        }
        throw Failure.download
    }

    private func inspect(_ model: Model, at url: URL, progress: Reporter) async throws -> Check {
        guard let identity = model.identity(at: url) else { throw Failure.invalid(model.rawValue) }
        let digest = try await Self.digest(url, progress: progress)
        try Task.checkCancellation()
        guard identity == model.identity(at: url) else { throw Failure.invalid(model.rawValue) }
        return Check(identity: identity, digest: digest)
    }
}

// MARK: - ModelDownloadProgress

private final class ModelDownloadProgress: NSObject, URLSessionDownloadDelegate {
    // MARK: Lifecycle

    init(reporter: @escaping ModelInstaller.Reporter) {
        self.reporter = reporter
    }

    // MARK: Internal

    let reporter: ModelInstaller.Reporter

    func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo _: URL) {}

    func urlSession(
        _: URLSession, downloadTask _: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64
    ) {
        // Avoid scheduling UI updates for every network buffer.
        let step: Int64 = 1024 * 1024
        if totalBytesWritten / step > (totalBytesWritten - bytesWritten) / step {
            reporter(totalBytesWritten)
        }
    }
}
