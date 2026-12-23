import CryptoKit
import Darwin
import Foundation

// MARK: - PaperFailure

enum PaperFailure: LocalizedError {
    case invalidPDF
    case failedPage
    case outputConflict
    case emptyTranslation

    // MARK: Internal

    var errorDescription: String? {
        switch self {
        case .invalidPDF:
            String(localized: "paper.invalid", defaultValue: "Unable to read the PDF. The file may be locked.")
        case .failedPage:
            String(localized: "paper.failed_page", defaultValue: "Unable to render a PDF page.")
        case .outputConflict:
            String(
                localized: "paper.output_conflict",
                defaultValue: "This folder contains other files or edited translations. Choose a new folder."
            )
        case .emptyTranslation:
            String(localized: "paper.empty", defaultValue: "No translation was returned. Please try again.")
        }
    }
}

// MARK: - PaperOutput

/// A job owns one folder. Check the previous export's digest before replacing it,
/// including when a document is edited in another app while translation runs.
final class PaperOutput {
    // MARK: Lifecycle

    init(folder: URL, pdf: Data, fast: Bool) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw PaperFailure.outputConflict }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw PaperFailure.outputConflict }
        self.directory = handle
        self.markdown = folder.appendingPathComponent("bilingual.md")
        self.checkpoint = folder.appendingPathComponent(".easydict-paper.json")
        self.assets = folder.appendingPathComponent("assets")
        let source = Self.digest(pdf)
        self.state = Resume(source: source, fast: fast)
        if try Self.fileExists(checkpoint) {
            guard let saved = try? JSONDecoder().decode(Resume.self, from: Data(contentsOf: checkpoint)),
                  saved.source == source
            else { throw PaperFailure.outputConflict }
            state.published = saved.published
            state.pending = saved.pending
            state.completed = saved.completed
            state.translations = saved.translations
            _ = try Self.fileExists(assets, kind: .typeDirectory)
            if fast == saved.fast {
                for page in saved.pages {
                    guard try page.allSatisfy({ block in
                        guard let asset = block.asset else { return true }
                        guard let match = asset.wholeMatch(of: #/assets/([0-9a-f]{64})\.png/#) else {
                            throw PaperFailure.outputConflict
                        }
                        let url = folder.appendingPathComponent(asset)
                        guard try Self.fileExists(url) else { return false }
                        let data = try Data(contentsOf: url, options: .mappedIfSafe)
                        guard Self.digest(data) == match.1 else { throw PaperFailure.outputConflict }
                        return true
                    }) else { break }
                    state.pages.append(page)
                }
            }
            state.published = try verifiedDigest()
            if state.published == nil { state.completed = 0 }
            state.pending = nil
        } else {
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            guard files.allSatisfy({ $0 == ".DS_Store" }) else { throw PaperFailure.outputConflict }
            try persist(first: true)
        }
    }

    // MARK: Internal

    let markdown: URL

    func recognizedPage(at index: Int) -> [PaperBlock]? {
        state.pages.indices.contains(index) ? state.pages[index] : nil
    }

    func cache(page: [PaperBlock]) {
        state.pages.append(page)
    }

    func cachedTranslation(for text: String) -> String? {
        state.translations[Self.digest(Data(text.utf8))]
    }

    func cache(translation: String, for text: String) {
        state.translations[Self.digest(Data(text.utf8))] = translation
    }

    func saveImage(_ data: Data) throws -> String {
        try checkFolder()
        let file = Self.digest(data) + ".png"
        let url = assets.appendingPathComponent(file)
        if try !Self.fileExists(assets, kind: .typeDirectory) {
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
        }
        if try Self.fileExists(url) {
            guard try Data(contentsOf: url) == data else { throw PaperFailure.outputConflict }
        } else {
            try data.write(to: url, options: .withoutOverwriting)
        }
        return "assets/" + file
    }

    /// If interrupted between the checkpoint and the export, either digest is safe to resume.
    @discardableResult
    func publish(_ text: String, completed: Int, final: Bool) throws -> Bool {
        // A different parsing mode may be rebuilding pages behind a previous complete export.
        // Save its work without truncating the readable copy or offering a stale preview.
        guard final || completed >= state.completed else {
            try persist()
            return false
        }
        let data = Data(text.utf8)
        state.pending = Self.digest(data)
        state.completed = completed
        try persist()
        if try verifiedDigest() != nil {
            try data.write(to: markdown, options: .atomic)
        } else {
            try data.write(to: markdown, options: .withoutOverwriting)
        }
        state.published = state.pending
        state.pending = nil
        if final { try persist() }
        return true
    }

    func persist(first: Bool = false) throws {
        try checkFolder()
        let data = try JSONEncoder().encode(state)
        if !first, try Self.fileExists(checkpoint) {
            try data.write(to: checkpoint, options: .atomic)
        } else {
            try data.write(to: checkpoint, options: .withoutOverwriting)
        }
    }

    // MARK: Private

    private struct Resume: Codable {
        let source: String
        let fast: Bool
        var pages: [[PaperBlock]] = []
        var translations: [String: String] = [:]
        var completed = 0
        var published: String?
        var pending: String?
    }

    private let checkpoint: URL
    private let assets: URL
    private let directory: FileHandle
    private var state: Resume

    private static func fileExists(_ url: URL, kind: FileAttributeType = .typeRegular) throws -> Bool {
        do {
            let metadata = try FileManager.default.attributesOfItem(atPath: url.path)
            guard metadata[.type] as? FileAttributeType == kind else { throw PaperFailure.outputConflict }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A Finder rename or replacement must not redirect a running export into another folder.
    private func checkFolder() throws {
        var original = stat()
        var current = stat()
        guard fstat(directory.fileDescriptor, &original) == 0,
              lstat(markdown.deletingLastPathComponent().path, &current) == 0,
              current.st_dev == original.st_dev, current.st_ino == original.st_ino
        else { throw PaperFailure.outputConflict }
    }

    private func verifiedDigest() throws -> String? {
        guard try Self.fileExists(markdown) else { return nil }
        let digest = try Self.digest(Data(contentsOf: markdown))
        guard digest == state.published || digest == state.pending else { throw PaperFailure.outputConflict }
        return digest
    }
}
