import Foundation

// MARK: - LocalInference

/// Runs one model at a time. Only paper requests for the same ready worker can share it.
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
        var translationFile: LocalModelFiles.File?
    }

    enum ReleaseReason: String, Sendable {
        case idleTimeout, memoryWarning, memoryCritical, manual, paperStarted, paperEnded
        case filesChanged, cancelled, requestFailed, appExit, workerExited
    }

    enum Pressure: Equatable {
        case normal
        case warning(since: ContinuousClock.Instant)
        case critical

        // MARK: Internal

        mutating func update(_ event: DispatchSource.MemoryPressureEvent, at now: ContinuousClock.Instant) {
            if event.contains(.critical) {
                self = .critical
            } else if event.contains(.warning) {
                if case .warning = self { return }
                self = .warning(since: now)
            } else {
                self = .normal
            }
        }
    }

    enum Model: String, CaseIterable, Sendable {
        case translation, ocr

        // MARK: Internal

        var defaultIdleSeconds: Int { self == .translation ? 600 : 60 }

        var idleSeconds: Int {
            let key = self == .translation ? translationIdleKey : ocrIdleKey
            let seconds = UserDefaults.standard.integer(forKey: key)
            return seconds > 0 ? max(60, seconds) : defaultIdleSeconds
        }

        /// Pressure can shorten a user timeout, never extend it. Keep the original idle start on recovery.
        func idleDeadline(
            since: ContinuousClock.Instant,
            seconds: Int,
            pressure: Pressure
        )
            -> (instant: ContinuousClock.Instant, reason: ReleaseReason) {
            let normal = since + .seconds(seconds)
            switch pressure {
            case .critical: return (since, .memoryCritical)
            case let .warning(warningStart):
                if self == .ocr { return (since, .memoryWarning) }
                let early = max(since + .seconds(300), warningStart + .seconds(60))
                if early < normal { return (early, .memoryWarning) }
            case .normal: break
            }
            return (normal, .idleTimeout)
        }
    }

    static let shared = LocalInference()
    static let paperSlots = 2
    static let translationIdleKey = "localAI.translationIdleSeconds"
    static let ocrIdleKey = "localAI.ocrIdleSeconds"

    /// Retired sub-minute choices map to the shortest supported whole minute.
    static func migrateIdleSettings(in defaults: UserDefaults = .standard) {
        for key in [translationIdleKey, ocrIdleKey] {
            let seconds = defaults.integer(forKey: key)
            if seconds == 15 || seconds == 30 { defaults.set(60, forKey: key) }
        }
    }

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
        source: TranslationLanguage = .auto,
        target: TranslationLanguage,
        priority: Bool = true,
        onUpdate: (@Sendable (String) -> ())? = nil
    ) async throws
        -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return try await perform(
            .translation(text: text, source: source, target: target),
            priority: priority,
            onUpdate: onUpdate
        )
    }

    func recognize(_ png: Data, prompt: String = "OCR:", priority: Bool = true) async throws -> String {
        guard !png.isEmpty else { throw Failure.rejected }
        return try await perform(.ocr(png: png, prompt: prompt), priority: priority, onUpdate: nil)
    }

    func status() -> Status {
        Status(
            translation: state(for: .translation),
            ocr: state(for: .ocr),
            translationFile: workers[.translation]?.file
        )
    }

    /// Frees idle workers immediately. A running job can finish its current paragraph safely.
    func release(reason: ReleaseReason = .manual) {
        for model in Model.allCases {
            // Paper translation and selection share a worker and its original idle timer.
            if reason == .paperEnded, model == .translation { continue }
            if model == active {
                releaseAfterUse = reason
            } else {
                unload(model, reason: reason)
            }
        }
    }

    /// Switching weights must not interrupt a request that has already started.
    func translationChanged() async {
        let selected = await LocalModelManager.shared.translation.file
        guard let worker = workers[.translation], worker.file != selected else { return }
        if active == .translation {
            if releaseAfterUse == nil { releaseAfterUse = .filesChanged }
        } else {
            unload(.translation, reason: .filesChanged)
        }
    }

    func memoryPressureChanged(_ event: DispatchSource.MemoryPressureEvent) {
        pressure.update(event, at: .now)
        if let active, releaseAfterUse == nil {
            if event.contains(.critical) {
                releaseAfterUse = .memoryCritical
            } else if active == .ocr, event.contains(.warning) {
                releaseAfterUse = .memoryWarning
            }
        }
        reschedule()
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
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: .global()
        )
        // Consume transitions in order so a late warning cannot override a recovery.
        let (events, continuation) = AsyncStream<DispatchSource.MemoryPressureEvent>.makeStream()
        source.setEventHandler { [weak source] in
            if let source { continuation.yield(source.data) }
        }
        Task {
            for await event in events {
                await shared.memoryPressureChanged(event)
                if !event.isDisjoint(with: [.critical, .warning]) { await PaperLayout.shared.release() }
            }
        }
        source.activate()
        return source
    }()

    private var workers: [Model: LocalModelServer] = [:]
    private var idle: [Model: Idle] = [:]
    private var waiting: [Waiting] = []
    private var active: Model?
    private var inFlight = 0
    private var paperWorkerReady = false
    private var loading = false
    private var pressure = Pressure.normal
    private var releaseAfterUse: ReleaseReason?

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
        // Reacquire on retry so a failed worker is replaced only after its other request finishes.
        for attempt in 0 ... 1 {
            try await reserve(model, priority: priority)
            defer { finish(model) }
            try Task.checkCancellation()
            do {
                let file: LocalModelFiles.File = model == .translation
                    ? await LocalModelManager.shared.translation.file : .ocr
                let slots = priority ? 1 : Self.paperSlots
                let needsSlots = (workers[model]?.slots ?? 0) < slots
                if workers[model]?.canReuse != true || workers[model]?.file != file || needsSlots {
                    guard inFlight == 1 else { throw Failure.interrupted }
                    paperWorkerReady = false
                    unload(model, reason: needsSlots ? .paperStarted : .filesChanged)
                    if releaseAfterUse == .filesChanged { releaseAfterUse = nil }
                    loading = true
                    let worker = try await LocalModelServer(model: model, file: file, slots: slots)
                    workers[model] = worker
                    try await worker.waitUntilReady()
                    guard worker.canReuse else { throw Failure.interrupted }
                    loading = false
                    if model == .translation { await translationChanged() }
                }
                guard let worker = workers[model], worker.isRunning else { throw Failure.interrupted }
                if !priority {
                    paperWorkerReady = true
                    admitNext()
                }
                let answer = try await worker.client.generate(input, onUpdate: onUpdate)
                try Task.checkCancellation()
                if model == .translation, answer.isEmpty { throw Failure.rejected }
                return answer
            } catch {
                // Cancelling a selection or pausing a paper only closes its HTTP stream.
                let reusable = model == .translation && !loading && workers[model]?.isRunning == true
                loading = false
                if Task.isCancelled || error is CancellationError {
                    if !reusable { releaseAfterUse = .cancelled }
                    throw CancellationError()
                }
                if error is ModelInstaller.Failure { throw error }
                if let failure = error as? Failure, [.contextLengthExceeded, .rejected].contains(failure) {
                    throw failure
                }
                releaseAfterUse = .requestFailed
                if let failure = error as? Failure, [.missingServer, .missingModel, .timedOut].contains(failure) {
                    throw failure
                }
                if (error as? URLError)?.code == .timedOut { throw Failure.timedOut }
                if attempt == 1 { throw error as? Failure ?? Failure.interrupted }
            }
        }
        throw Failure.interrupted
    }

    private func unload(_ model: Model, reason: ReleaseReason) {
        idle.removeValue(forKey: model)?.timer.cancel()
        workers.removeValue(forKey: model)?.stop(reason: reason)
    }

    private func schedule(_ model: Model, since: ContinuousClock.Instant) {
        idle.removeValue(forKey: model)?.timer.cancel()
        let (deadline, reason) = model.idleDeadline(since: since, seconds: model.idleSeconds, pressure: pressure)
        guard deadline > .now else {
            unload(model, reason: reason)
            return
        }
        let timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, active != model else { return }
            unload(model, reason: reason)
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
                admitNext()
            }
        } onCancel: {
            Task { await self.cancelWaiting(id) }
        }
    }

    private func cancelWaiting(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        admitNext()
    }

    private func activate(_ model: Model) {
        idle.removeValue(forKey: model)?.timer.cancel()
        active = model
        inFlight = 1
        paperWorkerReady = false
    }

    private func finish(_ model: Model) {
        inFlight -= 1
        if inFlight == 0 {
            active = nil
            if let reason = releaseAfterUse {
                unload(model, reason: reason)
                releaseAfterUse = nil
            } else if workers[model] != nil {
                schedule(model, since: .now)
            }
        }
        admitNext()
    }

    /// Stop filling paper slots as soon as an interactive request is waiting.
    private func admitNext() {
        guard !waiting.isEmpty else { return }
        let index = waiting.firstIndex(where: \.priority) ?? waiting.startIndex
        let next = waiting[index]
        if let active {
            guard paperWorkerReady, !next.priority, active == next.model,
                  inFlight < Self.paperSlots, releaseAfterUse == nil,
                  pressure != .critical, workers[active]?.canReuse == true else { return }
            inFlight += 1
        } else {
            activate(next.model)
        }
        waiting.remove(at: index).continuation.resume()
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
