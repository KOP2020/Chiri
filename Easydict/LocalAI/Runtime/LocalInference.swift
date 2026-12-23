import Foundation

// MARK: - LocalInference

/// Coordinates one GPU request at a time across translation and OCR. Both workers start on demand.
actor LocalInference {
    // MARK: Lifecycle

    private init() {}

    // MARK: Internal

    enum State: Equatable, Sendable {
        case unloaded, loading, ready, busy
    }

    struct Status: Equatable, Sendable {
        let translation: State
        let ocr: State
    }

    enum Model: CaseIterable, Sendable {
        case translation, ocr

        // MARK: Internal

        var idleSeconds: Int {
            let key = self == .translation ? translationIdleKey : ocrIdleKey
            let seconds = UserDefaults.standard.integer(forKey: key)
            return seconds > 0 ? min(1800, seconds) : (self == .translation ? 300 : 60)
        }
    }

    static let shared = LocalInference()
    static let translationIdleKey = "localAI.translationIdleSeconds"
    static let ocrIdleKey = "localAI.ocrIdleSeconds"

    /// Final app termination only. Closes all control pipes and refuses new launches without blocking.
    static func shutdown() {
        LocalModelServer.shutdown()
    }

    /// The first request can be layout-only, before either GPU model is needed.
    static func observeMemoryPressure() {
        _ = pressureSource
    }

    static func releaseIdleModels() async {
        await shared.release()
        await PaperLayout.shared.release()
    }

    /// Delivers the entire translated prefix on each update. Document jobs use lower priority.
    func translate(
        _ text: String,
        target: String,
        priority: Bool = true,
        onUpdate: (@Sendable (String) -> ())? = nil
    ) async throws
        -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return try await perform(.translation(text: text, target: target), priority: priority, onUpdate: onUpdate)
    }

    func recognize(_ png: Data, prompt: String = "OCR:", priority: Bool = true) async throws -> String {
        guard !png.isEmpty else { throw Failure.rejected }
        return try await perform(.ocr(png: png, prompt: prompt), priority: priority, onUpdate: nil)
    }

    func status() -> Status {
        Status(translation: state(for: .translation), ocr: state(for: .ocr))
    }

    /// Frees idle workers immediately. A running job can finish its current paragraph safely.
    func release() {
        for model in Model.allCases {
            if model == active {
                releaseAfterUse = true
            } else {
                unload(model)
            }
        }
    }

    /// Apply settings changes to already idle workers without resetting how long they have been idle.
    func reschedule() {
        for (model, entry) in idle {
            schedule(model, since: entry.since)
        }
    }

    // MARK: Private

    private struct Waiting {
        let id: UUID
        let model: Model
        let priority: Bool
        let continuation: CheckedContinuation<(), Error>
    }

    private struct Idle {
        let since: ContinuousClock.Instant
        let timer: Task<(), Never>
    }

    private static let pressureSource: DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler {
            Task { await LocalInference.releaseIdleModels() }
        }
        source.activate()
        return source
    }()

    private var workers: [Model: LocalModelServer] = [:]
    private var idle: [Model: Idle] = [:]
    private var waiting: [Waiting] = []
    private var active: Model?
    private var loading = false
    private var releaseAfterUse = false

    // MARK: - Worker lifecycle

    private func state(for model: Model) -> State {
        if active == model {
            return loading || workers[model] == nil ? .loading : .busy
        }
        return workers[model]?.isRunning == true ? .ready : .unloaded
    }

    private func perform(
        _ input: LocalInferenceClient.Input,
        priority: Bool,
        onUpdate: (@Sendable (String) -> ())?
    ) async throws
        -> String {
        let model = input.model
        try await reserve(model, priority: priority)
        defer { finish(model) }

        // One retry recovers from a crashed worker or a port that was taken between bind and launch.
        for attempt in 0 ... 1 {
            try Task.checkCancellation()
            do {
                if workers[model]?.canReuse != true {
                    unload(model)
                    loading = true
                    let worker = try await LocalModelServer(model: model)
                    workers[model] = worker
                    try await worker.waitUntilReady()
                    guard worker.canReuse else { throw Failure.interrupted }
                    loading = false
                }
                guard let worker = workers[model], worker.isRunning else { throw Failure.interrupted }
                let answer = try await worker.client.generate(input, onUpdate: onUpdate)
                try Task.checkCancellation()
                if model == .translation, answer.isEmpty { throw Failure.rejected }
                return answer
            } catch {
                // A new selection cancels the previous HTTP stream. Keep its already loaded
                // translator warm so a rapid series of selections does not repeatedly load the GGUF.
                let reusable = priority && model == .translation && !loading && workers[model]?.isRunning == true
                loading = false
                if Task.isCancelled || error is CancellationError {
                    if !reusable { unload(model) }
                    throw CancellationError()
                }
                if error is ModelInstaller.Failure { throw error }
                if let failure = error as? Failure, [.contextLengthExceeded, .rejected].contains(failure) {
                    throw failure
                }
                unload(model)
                if let failure = error as? Failure, [.missingServer, .missingModel, .timedOut].contains(failure) {
                    throw failure
                }
                if (error as? URLError)?.code == .timedOut { throw Failure.timedOut }
                if attempt == 1 { throw error as? Failure ?? Failure.interrupted }
            }
        }
        throw Failure.interrupted
    }

    private func unload(_ model: Model) {
        idle.removeValue(forKey: model)?.timer.cancel()
        workers.removeValue(forKey: model)?.stop()
    }

    private func schedule(_ model: Model, since: ContinuousClock.Instant) {
        idle.removeValue(forKey: model)?.timer.cancel()
        let deadline = since + .seconds(model.idleSeconds)
        guard deadline > .now else {
            unload(model)
            return
        }
        let timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, active != model else { return }
            unload(model)
        }
        idle[model] = Idle(since: since, timer: timer)
    }

    // MARK: - Request queue

    private func reserve(_ model: Model, priority: Bool) async throws {
        try Task.checkCancellation()
        guard active != nil else {
            Self.observeMemoryPressure()
            activate(model)
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(Waiting(id: id, model: model, priority: priority, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiting(id) }
        }
    }

    private func cancelWaiting(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func activate(_ model: Model) {
        idle.removeValue(forKey: model)?.timer.cancel()
        active = model
    }

    private func finish(_ model: Model) {
        active = nil
        if releaseAfterUse {
            unload(model)
            releaseAfterUse = false
        } else if workers[model] != nil {
            schedule(model, since: .now)
        }
        guard !waiting.isEmpty else { return }
        let next = waiting.remove(at: waiting.firstIndex(where: \.priority) ?? waiting.startIndex)
        activate(next.model)
        next.continuation.resume()
    }
}

// MARK: LocalInference.Failure

extension LocalInference {
    enum Failure: LocalizedError, Equatable, Sendable {
        case missingServer, missingModel, launchFailed, timedOut, interrupted, rejected, contextLengthExceeded

        // MARK: Internal

        var errorDescription: String? {
            switch self {
            case .missingServer:
                String(
                    localized: "local_ai.error.missing_server",
                    defaultValue: "The local inference engine is missing. Reinstall the app."
                )
            case .missingModel:
                String(
                    localized: "local_ai.error.missing_model",
                    defaultValue: "Download the required model in Local AI settings."
                )
            case .launchFailed:
                String(
                    localized: "local_ai.error.launch_failed",
                    defaultValue: "The local model could not start. Check the model files and available memory."
                )
            case .timedOut:
                String(
                    localized: "local_ai.error.timed_out",
                    defaultValue: "Local inference timed out. Try a shorter selection or a smaller image."
                )
            case .interrupted:
                String(
                    localized: "local_ai.error.interrupted",
                    defaultValue: "The local model stopped unexpectedly. Please try again."
                )
            case .rejected:
                String(
                    localized: "local_ai.error.rejected",
                    defaultValue: "The local model could not process this text or image."
                )
            case .contextLengthExceeded:
                String(
                    localized: "local_ai.error.context_length_exceeded",
                    defaultValue: "The content exceeds the model’s context limit. Try a shorter selection or a smaller image."
                )
            }
        }
    }
}
