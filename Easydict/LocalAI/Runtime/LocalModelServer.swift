import Darwin
import Foundation
import os

/// A single, lazily launched llama.cpp worker. Its parent holds the only write end of a lifetime pipe.
final class LocalModelServer: Sendable {
    // MARK: Lifecycle

    init(model: LocalInference.Model, file: LocalModelFiles.File, slots: Int) async throws {
        self.slots = slots
        self.file = file
        let executable = ProcessInfo.processInfo.environment["EASYDICT_LLAMA_SERVER"].map(URL.init(fileURLWithPath:))
            ?? Bundle.main.url(forAuxiliaryExecutable: "llama-server")
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw LocalInference.Failure.missingServer
        }
        let weights = file.url
        let projector = model == .ocr ? LocalModelFiles.projectorURL : nil
        guard FileManager.default.isReadableFile(atPath: weights.path),
              projector.map({ FileManager.default.isReadableFile(atPath: $0.path) }) ?? true else {
            throw LocalInference.Failure.missingModel
        }
        self.files = try await LocalModelManager.shared.prepareForUse(
            model == .translation ? [file] : [file, .projector]
        )
        try Task.checkCancellation()

        let port = try Self.ephemeralPort()
        let key = UUID().uuidString
        self.client = LocalInferenceClient(port: port, key: key, alias: identifier.uuidString, file: file)
        var arguments = [
            "--model", weights.path, "--host", "127.0.0.1", "--port", String(port),
            "--alias", identifier.uuidString, "--offline", "--no-webui", "--no-slots",
            // llama.cpp divides the context evenly between independent slots.
            "--parallel", String(slots), "--ctx-size", String(8192 * slots), "--no-context-shift",
            "--cache-ram", "0", "--poll", "0", "--gpu-layers", "99",
        ]
        if file == .gemma {
            // TranslateGemma receives a preformatted turn through the completion endpoint.
            arguments += ["--no-jinja", "--chat-template", "chatml"]
        } else {
            arguments.append("--jinja")
        }
        if let projector {
            arguments += ["--mmproj", projector.path]
        }

        // Pass paths as positional arguments only. The shell waits for the server; a second blocking
        // read watches for EOF even when macOS force-quits the app before it can run a shutdown hook.
        let lifetime = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.supervisor, "easydict-inference", executable.path] + arguments
        process.environment = [
            "HOME": NSHomeDirectory(),
            "TMPDIR": NSTemporaryDirectory(),
            "PATH": "/usr/bin:/bin",
            "LLAMA_API_KEY": key,
        ]
        process.standardInput = lifetime
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [identifier] _ in Self.closeControl(identifier, reason: .workerExited) }
        let registered = Self.controls.withLock { controls in
            guard controls != nil else { return false }
            controls?[identifier] = Control(pipe: lifetime.fileHandleForWriting, model: model)
            return true
        }
        guard registered else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            stop(reason: .requestFailed)
            throw LocalInference.Failure.launchFailed
        }
    }

    deinit {
        stop(reason: .cancelled)
    }

    // MARK: Internal

    let file: LocalModelFiles.File
    let slots: Int
    let client: LocalInferenceClient

    var isRunning: Bool {
        process.isRunning && Self.controls.withLock { $0?[identifier] != nil }
    }

    var canReuse: Bool { isRunning && files.isCurrent }

    /// Called synchronously from applicationWillTerminate, independent of the inference actor.
    static func shutdown() {
        let handles = controls.withLock { registry in
            defer { registry = nil }
            return registry?.values
        }
        handles?.forEach { $0.close(reason: .appExit) }
    }

    /// A successful readiness check must identify the process that we launched on this port.
    func waitUntilReady() async throws {
        let deadline = ContinuousClock.now + .seconds(45)
        while isRunning {
            try Task.checkCancellation()
            do {
                if try await client.isReady() { return }
            } catch let error as URLError
                where [.cannotConnectToHost, .networkConnectionLost, .timedOut].contains(error.code) {
                // The worker can take a few seconds to bind the socket and map the model.
            }
            guard ContinuousClock.now < deadline else { throw LocalInference.Failure.timedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LocalInference.Failure.launchFailed
    }

    func stop(reason: LocalInference.ReleaseReason) {
        Self.closeControl(identifier, reason: reason)
        client.invalidate()
    }

    // MARK: Private

    /// Only the path that removes this control from the registry records an unload.
    private struct Control: Sendable {
        let pipe: FileHandle
        let model: LocalInference.Model

        func close(reason: LocalInference.ReleaseReason) {
            try? pipe.close()
            logger
                .notice(
                    "Unloaded model=\(model.rawValue, privacy: .public) reason=\(reason.rawValue, privacy: .public)"
                )
        }
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Chiri", category: "LocalInference")
    private static let controls = OSAllocatedUnfairLock<[UUID: Control]?>(initialState: [:])

    private static let supervisor = """
    exec 3<&0
    "$@" </dev/null 3<&- &
    server=$!
    {
        read -r stop <&3
        kill -KILL "$server" 2>/dev/null
    } &
    guard=$!
    wait "$server"
    result=$?
    kill -KILL "$guard" 2>/dev/null
    wait "$guard" 2>/dev/null
    exit "$result"
    """

    private let identifier = UUID()
    private let process = Process()
    private let files: ModelInstaller.VerifiedFiles

    private static func closeControl(_ identifier: UUID, reason: LocalInference.ReleaseReason) {
        let handle = controls.withLock { $0?.removeValue(forKey: identifier) }
        handle?.close(reason: reason)
    }

    private static func ephemeralPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw LocalInference.Failure.launchFailed }
        defer { close(descriptor) }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let success = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(descriptor, socketAddress, length) == 0 &&
                    getsockname(descriptor, socketAddress, &length) == 0
            }
        }
        guard success else { throw LocalInference.Failure.launchFailed }
        return UInt16(bigEndian: address.sin_port)
    }
}
