import CoreGraphics
import Darwin
import Foundation

// MARK: - PaperRegion

struct PaperRegion: Sendable, Equatable {
    let label: String
    /// Pixel bounds in the rendered page, with the origin at the upper left.
    let rect: CGRect
}

// MARK: - PaperLayout

/// One CPU layout session is shared across pages and dropped between documents.
actor PaperLayout {
    // MARK: Internal

    enum Failure: LocalizedError {
        case unavailable, detection

        // MARK: Internal

        var errorDescription: String? {
            switch self {
            case .unavailable: String(
                    localized: "paper.layout_unavailable",
                    defaultValue: "Install the layout model in Local AI settings."
                )
            case .detection: String(
                    localized: "paper.layout_error",
                    defaultValue: "Page layout analysis failed. Verify the layout model and try again."
                )
            }
        }
    }

    static let shared = PaperLayout()

    var isLoaded: Bool { session?.process.isRunning == true }

    static func decode(_ data: Data, width: Int, height: Int) throws -> [PaperRegion] {
        let fields = try JSONDecoder().decode([[CGFloat]].self, from: data)
        let scaleX = CGFloat(width) / 800
        let scaleY = CGFloat(height) / 800
        guard fields.count <= 300, width > 0, height > 0 else { throw Failure.detection }
        return try fields.map { row in
            guard row.count == 5, let index = Int(exactly: row[0]), labels.indices.contains(index),
                  row[1] >= 0, row[2] >= 0, row[3] <= 800, row[4] <= 800,
                  row[1] < row[3], row[2] < row[4] else { throw Failure.detection }
            let rect = CGRect(
                x: row[1] * scaleX, y: row[2] * scaleY,
                width: (row[3] - row[1]) * scaleX, height: (row[4] - row[2]) * scaleY
            )
            return PaperRegion(label: labels[index], rect: rect.integral)
        }
    }

    static func render(_ image: CGImage) throws -> Data {
        var bytes = Data(count: 800 * 800 * 4)
        try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            guard let context = CGContext(
                data: buffer.baseAddress, width: 800, height: 800, bitsPerComponent: 8,
                bytesPerRow: 3200, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags
            ) else { throw Failure.detection }
            let rect = CGRect(x: 0, y: 0, width: 800, height: 800)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            context.interpolationQuality = .high
            context.draw(image, in: rect)
        }
        return bytes
    }

    func detect(_ image: CGImage) async throws -> [PaperRegion] {
        try Task.checkCancellation()
        LocalInference.observeMemoryPressure()
        if session?.canReuse != true {
            release()
            guard FileManager.default.isReadableFile(atPath: LocalModelFiles.layoutURL.path) else {
                throw Failure.unavailable
            }
            let files = try await LocalModelManager.shared.prepareForUse([.layout])
            try Task.checkCancellation()
            if session?.canReuse != true { session = try Session(files: files) }
        }
        idle?.cancel()
        defer {
            idle = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(45))
                    await self?.release()
                } catch {}
            }
        }
        let rendered = try Self.render(image)
        guard let session else { throw Failure.unavailable }
        do {
            let reply = try session.send(rendered)
            try Task.checkCancellation()
            return try Self.decode(reply, width: image.width, height: image.height)
        } catch {
            release()
            if error is CancellationError { throw CancellationError() }
            throw Failure.detection
        }
    }

    func release() {
        idle?.cancel()
        idle = nil
        session = nil
    }

    // MARK: Private

    /// Only the actor accesses this pair of pipes. The child exits on EOF or a bounded inference timeout.
    private final class Session {
        // MARK: Lifecycle

        init(files: ModelInstaller.VerifiedFiles) throws {
            guard let binary = Bundle.main.url(forAuxiliaryExecutable: "paper-layout"),
                  files.isCurrent else {
                throw Failure.unavailable
            }
            self.files = files
            process.executableURL = binary
            process.arguments = [LocalModelFiles.layoutURL.path]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        deinit {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }

        // MARK: Internal

        let process = Process()

        var canReuse: Bool { process.isRunning && files.isCurrent }

        func send(_ data: Data) throws -> Data {
            try input.fileHandleForWriting.write(contentsOf: data)
            var reply = Data()
            // FileHandle.read(upToCount:) can wait for the full buffer on a pipe whose other
            // end stays open for the next page. A POSIX read returns as soon as a line arrives.
            var buffer = [UInt8](repeating: 0, count: 8192)
            let descriptor = output.fileHandleForReading.fileDescriptor
            while reply.last != 10 {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0, reply.count + count <= 32_768 else { throw Failure.detection }
                reply.append(contentsOf: buffer.prefix(count))
            }
            return reply
        }

        // MARK: Private

        private let input = Pipe()
        private let output = Pipe()
        private let files: ModelInstaller.VerifiedFiles
    }

    // The order is part of the PP-DocLayoutV4 model contract.
    private static let labels = [
        "abstract", "algorithm", "aside_text", "chart", "content", "display_formula", "doc_title",
        "figure_title", "footer", "footer_image", "footnote", "formula_number", "header", "header_image",
        "image", "inline_formula", "number", "paragraph_title", "reference", "reference_content",
        "seal", "table", "text", "vertical_text", "vision_footnote",
    ]

    private var session: Session?
    private var idle: Task<(), Never>?
}
