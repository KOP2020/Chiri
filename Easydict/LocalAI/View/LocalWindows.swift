import AppKit
import SwiftUI

/// A closed view releases its thumbnails and status observer. The document job can keep running.
@MainActor
final class LocalWindows: NSObject, NSWindowDelegate {
    // MARK: Internal

    static let shared = LocalWindows()

    let paper = PaperJob()

    func showPaper(_ url: URL? = nil) {
        if let url { paper.select(url) }
        present("paper.title", size: CGSize(width: 610, height: 514)) {
            PaperWindowView(job: paper)
        }
    }

    func showPreview(_ file: URL) {
        let key = "paper.preview"
        if previewURL != file {
            windows[key]?.close()
            previewURL = file
        }
        present(key, size: CGSize(width: 760, height: min(760, (NSScreen.main?.visibleFrame.height ?? 810) - 62))) {
            PaperPreview(url: file, job: paper)
        }
    }

    func showModels() {
        LocalModelManager.shared.refresh()
        present("local_models.title", size: CGSize(width: 590, height: 550)) {
            LocalModelsView()
        }
    }

    func showSetupIfNeeded() {
        if paper.source == nil, !UserDefaults.standard.bool(forKey: "localAI.didShowSetup") {
            UserDefaults.standard.set(true, forKey: "localAI.didShowSetup")
            showModels()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let key = window.identifier?.rawValue else { return }
        windows[key] = nil
    }

    // MARK: Private

    private var previewURL: URL?
    private var windows: [String: NSWindow] = [:]

    private func present<Content: View>(_ key: String, size: CGSize, @ViewBuilder content: () -> Content) {
        NSApp.activateApp()
        if let window = windows[key] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(key)
        window.delegate = self
        window.contentMinSize = CGSize(width: min(570, size.width - 42), height: 465)
        window.contentView = NSHostingView(rootView: content().appLanguage { [weak window] in
            window?.title = NSLocalizedString(key, comment: "")
        })
        window.setContentSize(size)
        window.center()
        window.setFrameAutosaveName(key)
        windows[key] = window
        window.makeKeyAndOrderFront(nil)
    }
}
