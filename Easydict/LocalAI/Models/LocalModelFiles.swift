import Darwin
import Foundation

/// Model files belong to this app and are independent of the app bundle and other translation tools.
enum LocalModelFiles {
    enum File: String, CaseIterable, Sendable, Identifiable {
        case translation = "Hy-MT3-1.8B-Q8_0.gguf"
        case ocr = "PaddleOCR-VL-1.8-GGUF.gguf"
        case projector = "PaddleOCR-VL-1.8-GGUF-mmproj.gguf"
        case layout = "inference.onnx"

        // MARK: Internal

        var id: Self { self }
        var url: URL { directory.appendingPathComponent(rawValue) }

        var remote: URL {
            let revision = switch self {
            case .translation: "tencent/Hy-MT3-1.8B-GGUF/resolve/02969629feae5b30a9c084179517a5de188f8862"
            case .ocr, .projector: "PaddlePaddle/PaddleOCR-VL-1.8-GGUF/resolve/160d75aebaf1c56c6bd3b8b195e14d2a2b9b52a2"
            case .layout: "PaddlePaddle/PP-DocLayoutV4_onnx/resolve/beb3488e0d7f3a3610d5dc9c2277de8fbdf40d1c"
            }
            return URL(string: "https://huggingface.co/\(revision)/\(rawValue)")!
        }

        var bytes: Int64 {
            switch self {
            case .translation: 1_908_528_448
            case .ocr: 935_768_736
            case .projector: 881_770_560
            case .layout: 136_832_715
            }
        }

        var digest: String {
            switch self {
            case .translation: "03e246991a57d31fe01ac203331e032eabd327ffd0098e570411b811f6119af8"
            case .ocr: "01583c92c074f87c87b6b79f40097848fdc79c752eb312dd77dfed4af61414ac"
            case .projector: "7562bdda11508e21e988791409a01b2e65a7e7dd97d8ecd5baec475ec76ab567"
            case .layout: "47e158c877ba082674a00463e01a52aa84917f3ba5a2c77731688c85eb4b6e75"
            }
        }

        func identity(at source: URL) -> Identity? {
            guard let identity = Identity(at: source), identity.bytes == bytes else { return nil }
            return identity
        }
    }

    /// File IDs detect replacement. Nanosecond metadata changes also invalidate in-place edits.
    struct Identity: Equatable, Sendable {
        // MARK: Lifecycle

        init?(at url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            self.device = info.st_dev
            self.inode = info.st_ino
            self.bytes = info.st_size
            self.modified = info.st_mtimespec.tv_sec
            self.modifiedNanos = info.st_mtimespec.tv_nsec
            self.changed = info.st_ctimespec.tv_sec
            self.changedNanos = info.st_ctimespec.tv_nsec
        }

        // MARK: Internal

        let bytes: Int64

        /// A same-volume rename changes ctime, but keeps the inode, size and modification time.
        func matchesMovedFile(_ other: Self) -> Bool {
            device == other.device && inode == other.inode && bytes == other.bytes &&
                modified == other.modified && modifiedNanos == other.modifiedNanos
        }

        // MARK: Private

        private let device: dev_t
        private let inode: ino_t
        private let modified: Int
        private let modifiedNanos: Int
        private let changed: Int
        private let changedNanos: Int
    }

    static var directory: URL {
        AppPathManager.current.appSupportDirectory.appendingPathComponent("models", isDirectory: true)
    }

    static var translationURL: URL { File.translation.url }
    static var ocrURL: URL { File.ocr.url }
    static var projectorURL: URL { File.projector.url }
    static var layoutURL: URL { File.layout.url }
}
