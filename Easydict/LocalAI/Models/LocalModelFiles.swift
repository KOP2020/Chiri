import Darwin
import Foundation

/// Model files belong to this app and are independent of the app bundle and other translation tools.
enum LocalModelFiles {
    enum Translation: String, CaseIterable, Sendable {
        case q4, q8, indexQ4, indexQ8, niu, gemma

        // MARK: Internal

        var file: File {
            switch self {
            case .q4: .translationQ4
            case .q8: .translationQ8
            case .indexQ4: .indexQ4
            case .indexQ8: .indexQ8
            case .niu: .niu
            case .gemma: .gemma
            }
        }

        var name: String {
            switch self {
            case .q4: "Hy-MT3 · 1.8B Q4"
            case .q8: "Hy-MT3 · 1.8B Q8"
            case .indexQ4: "Index-Translate · 2B Q4"
            case .indexQ8: "Index-Translate · 2B Q8"
            case .niu: "LMT-60 · 4B Q4"
            case .gemma: "TranslateGemma · 4B Q4"
            }
        }

        /// Keep an existing installation usable offline, even if the preferred file is missing.
        func resolved(in files: Set<File>) -> Self {
            if files.contains(file) { return self }
            return Self.allCases.first { files.contains($0.file) } ?? self
        }
    }

    enum File: String, CaseIterable, Sendable, Identifiable {
        case translationQ4 = "Hy-MT3-1.8B-Q4_K_M.gguf"
        case translationQ8 = "Hy-MT3-1.8B-Q8_0.gguf"
        case indexQ4 = "Index-Translate-2B.Q4_K_M.gguf"
        case indexQ8 = "Index-Translate-2B.Q8_0.gguf"
        case niu = "LMT-60-4B.Q4_K_M.gguf"
        case gemma = "translategemma-4b-it-Q4_K_M.gguf"
        case ocr = "PaddleOCR-VL-1.8-GGUF.gguf"
        case projector = "PaddleOCR-VL-1.8-GGUF-mmproj.gguf"
        case layout = "inference.onnx"

        // MARK: Internal

        var id: Self { self }
        var url: URL { directory.appendingPathComponent(rawValue) }

        var remote: URL {
            let revision = switch self {
            case .translationQ4, .translationQ8:
                "tencent/Hy-MT3-1.8B-GGUF/resolve/02969629feae5b30a9c084179517a5de188f8862"
            case .indexQ4, .indexQ8:
                "IndexTeam/Index-Translate-2B-GGUF/resolve/3a0eca6ce931d88d00614d427ab3ed8ff0743902"
            case .niu:
                "mradermacher/LMT-60-4B-GGUF/resolve/fd76914adb08e4aa076ef7044e0f3b54d5987a5d"
            case .gemma:
                "Menterium/translategemma-4b-it-GGUF/resolve/d1709f49e90452b9189e0144cc6826d199616921"
            case .ocr, .projector: "PaddlePaddle/PaddleOCR-VL-1.8-GGUF/resolve/160d75aebaf1c56c6bd3b8b195e14d2a2b9b52a2"
            case .layout: "PaddlePaddle/PP-DocLayoutV4_onnx/resolve/beb3488e0d7f3a3610d5dc9c2277de8fbdf40d1c"
            }
            return URL(string: "https://huggingface.co/\(revision)/\(rawValue)")!
        }

        var bytes: Int64 {
            switch self {
            case .translationQ4: 1_348_432_160
            case .translationQ8: 1_908_528_448
            case .indexQ4: 1_312_164_352
            case .indexQ8: 2_076_674_560
            case .niu: 2_716_068_544
            case .gemma: 2_489_909_312
            case .ocr: 935_768_736
            case .projector: 881_770_560
            case .layout: 136_832_715
            }
        }

        var digest: String {
            switch self {
            case .translationQ4: "bae6e591103654ff43ef0de7d1492f6e6df1f955505f6bb2cc52e86fc399a942"
            case .translationQ8: "03e246991a57d31fe01ac203331e032eabd327ffd0098e570411b811f6119af8"
            case .indexQ4: "044b313d29342bd3b2c77cbb64023ca0d209bd9b3247763f9d162767ef2d746a"
            case .indexQ8: "a09d287f41d297206947a2e51acc29dd03c8b22356111fdb1e289c0c97c173f3"
            case .niu: "6ab245a422b854b4582401c1240b64c35899fe1c816af059aa23b38ac9707bb4"
            case .gemma: "e7d9523174272fca61264b339f06d10c6115426267bb0f752b0124084e487b8e"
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

    static var projectorURL: URL { File.projector.url }
    static var layoutURL: URL { File.layout.url }
}
