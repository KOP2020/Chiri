import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

/// Keep ownership of an active job outside the window so closing it never cancels an export.
@MainActor
final class PaperJob: ObservableObject {
    // MARK: Internal

    enum Phase {
        case ready, working, cancelling, paused, finished, failed
    }

    @Published private(set) var source: URL?
    @Published private(set) var destination: URL?
    @Published private(set) var result: URL?
    @Published private(set) var previewVersion = 0
    @Published private(set) var error: String?
    @Published private(set) var phase = Phase.ready
    @Published private(set) var step = ""
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var fraction = 0.0
    @Published private(set) var started: Date?
    @Published private(set) var duration: TimeInterval = 0

    var busy: Bool { phase == .working || phase == .cancelling }

    var output: URL? {
        guard let source, let destination else { return nil }
        let stem = String(source.deletingPathExtension().lastPathComponent.prefix(72))
        return destination.appendingPathComponent(stem + " - Bilingual", isDirectory: true)
    }

    func choosePDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        present(panel) { [weak self] url in self?.select(url) }
    }

    func select(_ url: URL) {
        guard !busy else {
            error = I18nHelper.localizedString("paper.already_running")
            return
        }
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf" else {
            error = I18nHelper.localizedString("paper.only_pdf")
            return
        }
        source = url
        destination = url.deletingLastPathComponent()
        clearProgress()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        panel.prompt = I18nHelper.localizedString("paper.choose_folder")
        present(panel) { [weak self] url in
            self?.destination = url
            self?.clearProgress()
        }
    }

    func clearProgress() {
        guard !busy else { return }
        error = nil
        phase = .ready
        completed = 0
        total = 0
        fraction = 0
        duration = 0
        step = ""
        result = nil
    }

    func start(fast: Bool, quote: Bool) {
        guard let source, let destination, let output, !busy else { return }
        let elapsed = phase == .paused ? duration : 0
        if phase != .paused { clearProgress() }
        error = nil
        phase = .working
        started = Date().addingTimeInterval(-elapsed)
        let id = UUID()
        runID = id
        task = Task { [self] in
            let read = source.startAccessingSecurityScopedResource()
            let write = destination.startAccessingSecurityScopedResource()
            defer {
                if read { source.stopAccessingSecurityScopedResource() }
                if write { destination.stopAccessingSecurityScopedResource() }
                self.duration = -(self.started?.timeIntervalSinceNow ?? 0)
                self.started = nil
                self.task = nil
            }
            ProcessInfo.processInfo.disableSuddenTermination()
            defer { ProcessInfo.processInfo.enableSuddenTermination() }
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep], reason: "Local PDF translation"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let outcome: Result<URL, Error>
            do {
                let file = try await PaperTranslator().run(
                    pdf: source, outputDirectory: output, fast: fast, quoteTranslation: quote
                ) { [weak self] update in
                    await MainActor.run { [weak self] in
                        guard let self, runID == id, phase == .working else { return }
                        completed = update.completed
                        total = update.total
                        step = update.message
                        fraction = max(fraction, update.fraction)
                        if update.didPublish {
                            result = output.appendingPathComponent("bilingual.md")
                            previewVersion += 1
                        }
                    }
                }
                outcome = .success(file)
            } catch {
                outcome = .failure(error)
            }
            await PaperLayout.shared.release()
            await LocalInference.shared.release(reason: .paperEnded)
            self.error = nil
            switch outcome {
            case let .success(file):
                result = file
                completed = total
                phase = .finished
            case let .failure(failure):
                if failure is CancellationError {
                    phase = .paused
                } else {
                    phase = .failed
                    error = failure.localizedDescription
                }
            }
        }
    }

    func pauseBeforeQuitting() async {
        pause()
        await task?.value
    }

    func pause() {
        guard phase == .working else { return }
        phase = .cancelling
        task?.cancel()
    }

    // MARK: Private

    private var task: Task<(), Never>?
    private var runID = UUID()

    private func present(_ panel: NSOpenPanel, select: @escaping (URL) -> ()) {
        guard !busy, let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, self?.busy == false else { return }
            select(url)
        }
    }
}
