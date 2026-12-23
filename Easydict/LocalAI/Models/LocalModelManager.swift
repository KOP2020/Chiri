import AppKit
import Combine
import Foundation

@MainActor
final class LocalModelManager: ObservableObject {
    // MARK: Lifecycle

    init(
        installer: ModelInstaller = ModelInstaller(),
        defaults: UserDefaults = .standard,
        translationChanged: @escaping () -> () = {}
    ) {
        self.defaults = defaults
        self.translationChanged = translationChanged
        self.installer = installer
        refresh()
    }

    // MARK: Internal

    typealias Model = LocalModelFiles.File

    typealias Translation = LocalModelFiles.Translation

    struct Operation {
        let model: Model
        let action: Action
        var fraction: Double
        var verifying: Bool
    }

    enum Action {
        case download, verify, open(URL)
    }

    static let translationKey = "localAI.translationVariant"

    static let shared = LocalModelManager {
        Task { await LocalInference.shared.translationChanged() }
    }

    @Published private(set) var translation = Translation.q4

    @Published private(set) var installed = Set<Model>()
    @Published private(set) var operation: Operation?
    @Published private(set) var failure: String?
    @Published private(set) var verified = false

    var translationReady: Bool { installed.contains(translation.file) }
    var required: [Model] { [translation.file, .ocr, .projector, .layout] }
    var ready: Bool { required.allSatisfy(installed.contains) }

    /// Keep the working translator until its replacement has passed verification.
    func selectTranslation(_ choice: Translation) {
        guard task == nil, choice != translation else { return }
        if installer.state(of: choice.file) == .verified {
            activate(choice)
        } else {
            run([(choice.file, installed.contains(choice.file) ? .verify : .download)], selecting: choice)
        }
    }

    func refresh() {
        var available = Set<Model>()
        var checked = Set<Model>()
        for model in Model.allCases {
            switch installer.state(of: model) {
            case .verified:
                checked.insert(model)
                available.insert(model)
            case .unchecked: available.insert(model)
            case .invalid, .missing: continue
            }
        }
        if installed != available { installed = available }
        let preferred = defaults.string(forKey: Self.translationKey).flatMap(Translation.init(rawValue:)) ?? .q4
        let selected = preferred.resolved(in: available)
        if selected != translation {
            translation = selected
            translationChanged()
        }
        let allVerified = required.allSatisfy(checked.contains)
        if verified != allVerified { verified = allVerified }
    }

    /// Hash on the first launch and after a file change. Publish failures so the affected row can retry.
    @discardableResult
    func prepareForUse(_ models: [Model]) async throws -> ModelInstaller.VerifiedFiles {
        defer { refresh() }
        do {
            return try await installer.verifyForUse(models)
        } catch {
            if error is ModelInstaller.Failure, operation == nil { failure = error.localizedDescription }
            throw error
        }
    }

    func download(_ files: [Model]? = nil, replace: Bool = false) {
        refresh()
        run((files ?? required).filter { replace || !installed.contains($0) }.map { ($0, .download) })
    }

    func verify() {
        run(required.map { ($0, .verify) })
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = I18nHelper.localizedString("local_models.import_hint")
        guard panel.runModal() == .OK else { return }
        let items = panel.urls.compactMap { file -> (Model, Action)? in
            guard let model = Model(rawValue: file.lastPathComponent) else { return nil }
            return (model, .open(file))
        }
        guard !items.isEmpty, items.count == panel.urls.count else {
            failure = ModelInstaller.Failure.unknown.localizedDescription
            return
        }
        run(items)
    }

    func showFolder() {
        do {
            let url = installer.directory
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        } catch {
            failure = error.localizedDescription
        }
    }

    func cancel() {
        task?.cancel()
    }

    // MARK: Private

    private let defaults: UserDefaults
    private let translationChanged: () -> ()
    private let installer: ModelInstaller
    private var task: Task<(), Never>?
    private var taskID = UUID()

    private func activate(_ choice: Translation) {
        defaults.set(choice.rawValue, forKey: Self.translationKey)
        failure = nil
        refresh()
    }

    private func run(_ items: [(Model, Action)], selecting choice: Translation? = nil) {
        guard task == nil, !items.isEmpty else { return }
        failure = nil
        let id = UUID()
        taskID = id
        task = Task { [self] in
            defer {
                self.operation = nil
                self.task = nil
                refresh()
            }
            do {
                for (model, action) in items {
                    try Task.checkCancellation()
                    let download: Bool
                    if case .download = action { download = true } else { download = false }
                    operation = Operation(model: model, action: action, fraction: 0, verifying: !download)
                    let progress: ModelInstaller.Reporter = { [weak self] count in
                        Task { @MainActor [weak self] in
                            guard let self, taskID == id, var update = operation, update.model == model else { return }
                            let ratio = min(1, Double(count) / Double(model.bytes))
                            let checking = !download || count >= model.bytes
                            let fraction = download ? ratio * 0.95 + max(
                                0,
                                Double(count - model.bytes) / Double(model.bytes)
                            ) * 0.05 : ratio
                            update.fraction = max(update.fraction, min(1, fraction))
                            if checking { update.verifying = true }
                            operation = update
                        }
                    }
                    switch action {
                    case .download: try await installer.install(model, from: nil, progress: progress)
                    case let .open(url): try await installer.install(model, from: url, progress: progress)
                    case .verify: try await installer.verify(model, progress: progress)
                    }
                    if let choice { activate(choice) } else { refresh() }
                }
            } catch {
                if !Task.isCancelled {
                    failure = error.localizedDescription
                }
            }
        }
    }
}
