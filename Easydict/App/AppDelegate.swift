//
//  AppDelegate.swift
//  Easydict
//
//  Created by tisfeng on 2022/10/30.
//  Copyright © 2023 izual. All rights reserved.
//

import AppKit
import Combine

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    // MARK: Internal

    func applicationDidFinishLaunching(_ notification: Notification) {
        logInfo("程序启动")
        ShortcutManager.shared.setupShortcut()
        QueryWindowManager.shared.showMainWindowIfNeeded()
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        NSApp.appearance = MyConfiguration.shared.appearance.appKitAppearance
        LocalWindows.shared.showSetupIfNeeded()
        NotificationCenter.default.publisher(for: .vocabularyNotebookWriteFailed)
            .receive(on: DispatchQueue.main)
            .sink { notification in
                let directory = notification.userInfo?[UserInfoKey.vocabularyNotebookDirectory] as? String
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = I18nHelper.localizedString("vocabulary_notebook.write_failed_message")
                alert.informativeText = directory ?? ""
                alert.addButton(withTitle: I18nHelper.localizedString("ok"))
                alert.runModal()
            }
            .store(in: &subscriptions)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let pdf = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }) {
            LocalWindows.shared.showPaper(pdf)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let job = LocalWindows.shared.paper
        guard job.busy else { return .terminateNow }
        Task {
            await job.pauseBeforeQuitting()
            if job.phase == .failed, let error = job.error {
                let alert = NSAlert()
                alert.messageText = I18nHelper.localizedString("paper.failed")
                alert.informativeText = error
                alert.runModal()
                sender.reply(toApplicationShouldTerminate: false)
            } else {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !MyConfiguration.shared.hideMainWindow {
            QueryWindowManager.shared.showMainWindowIfNeeded()
        } else if !flag {
            if LocalWindows.shared.paper.busy {
                LocalWindows.shared.showPaper()
            } else if !LocalModelManager.shared.installed.contains(.translation) {
                LocalWindows.shared.showModels()
            } else {
                QueryWindowManager.shared.inputTranslate()
            }
        }
        return true
    }

    // MARK: Private

    private var subscriptions = Set<AnyCancellable>()

    @objc
    private func handleURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let rawURL = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let query = QueryURL.text(from: rawURL) else { return }
        QueryWindowManager.shared.showFloating(
            MyConfiguration.shared.shortcutSelectTranslateWindowType, queryText: query, autoQuery: true,
            actionType: .invokeQuery
        )
    }
}

// MARK: - QueryURL

/// Only explicit text queries may enter through Apple events.
enum QueryURL {
    // MARK: Internal

    static func isAppURL(_ text: String) -> Bool {
        guard let separator = text.range(of: "://") else { return false }
        return isAppScheme(String(text[..<separator.lowerBound]).removeInvisibleChar().trim())
    }

    static func text(from rawURL: String) -> String? {
        guard let separator = rawURL.range(of: "://query?text="),
              isAppScheme(String(rawURL[..<separator.lowerBound])) else { return nil }

        // PopClip can supply unescaped ampersands, hashes, slashes and literal percent signs.
        // Decode once, keeping encoded plus signs distinct from spaces.
        let encoded = rawURL[separator.upperBound...].replacingOccurrences(of: "+", with: " ")
        let query = (encoded.removingPercentEncoding ?? encoded).removeInvisibleChar().trim()
        guard !query.isEmpty, !isAppURL(query) else { return nil }
        return query
    }

    // MARK: Private

    private static func isAppScheme(_ scheme: String) -> Bool {
        ["easydict", "easydictd", "easydict-local", "easydictd-local"].contains(scheme.lowercased())
    }
}
