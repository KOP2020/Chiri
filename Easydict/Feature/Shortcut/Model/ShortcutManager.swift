//
//  ShortcutManager.swift
//  Easydict
//
//  Created by Sharker on 2024/1/20.
//  Copyright © 2024 izual. All rights reserved.

import AppKit
import Carbon
import Defaults
import Foundation
import Magnet

// MARK: - ShortcutManager

class ShortcutManager {
    // MARK: Internal

    static let shared = ShortcutManager()

    var confictShortcutTitle = ""

    func setupShortcut() {
        // Set default shortcuts for first launch
        if Defaults[.firstLaunch] {
            Defaults[.firstLaunch] = false
            setDefaultShortcutKeys()
        }

        // Bind global shortcut actions
        setupGlobalShortcutActions()
    }

    /// The selection shortcut needs two complete taps. Magnet fires on the
    /// second press, before we know whether Control is part of a key chord.
    func bindDoubleControl(_ enabled: Bool) {
        let center = NSWorkspace.shared.notificationCenter
        if let activationObserver {
            center.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        selectionEvents.stop()
        selectionGesture = DoubleControlGesture()
        guard enabled else { return }

        monitorSelectionGesture(trusted: AXIsProcessTrusted())
        activationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            selectionGesture = DoubleControlGesture()
            // Accessibility can be granted or revoked while System Settings is active.
            let trusted = AXIsProcessTrusted()
            if trusted != watchingGlobalEvents { monitorSelectionGesture(trusted: trusted) }
        }
    }

    // MARK: Private

    private var activationObserver: NSObjectProtocol?
    private let selectionEvents = EventMonitorEngine()
    private var selectionGesture = DoubleControlGesture()
    private var watchingGlobalEvents = false

    private func monitorSelectionGesture(trusted: Bool) {
        watchingGlobalEvents = trusted
        let events: NSEvent.EventTypeMask = [
            .flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]
        selectionEvents.monitor(type: trusted ? .both : .local, mask: events) { [weak self] event, _ in
            guard let self else { return }
            guard !MyConfiguration.shared.isRecordingSelectTextShortcutKey else {
                selectionGesture = DoubleControlGesture()
                return
            }
            guard selectionGesture.receive(event) else { return }
            Task { @MainActor in
                guard Self.usesDoubleControl(Defaults[.selectionShortcut]) else { return }
                ShortcutAction.selectTranslate.executeAction()
            }
        }
    }
}

// MARK: - DoubleControlGesture

/// Only gesture progress and timing survive each event. Ordinary keys and mouse
/// actions interrupt a tap without inspecting their key codes or characters.
struct DoubleControlGesture {
    // MARK: Internal

    mutating func receive(_ event: NSEvent) -> Bool {
        guard event.type == .flagsChanged,
              event.keyCode == kVK_Control || event.keyCode == kVK_RightControl else {
            phase = .idle
            return false
        }
        let flags = event.modifierFlags.intersection([.control, .option, .command, .shift, .function])
        if event.timestamp - start > 0.35 || event.timestamp < start { phase = .idle }
        switch (phase, flags) {
        case (.idle, .control):
            start = event.timestamp
            phase = .firstPress
        case (.firstPress, []):
            phase = .betweenTaps
        case (.betweenTaps, .control):
            phase = .secondPress
        case (.secondPress, []):
            phase = .idle
            return true
        default:
            phase = .idle
        }
        return false
    }

    // MARK: Private

    private enum Phase { case idle, firstPress, betweenTaps, secondPress }

    private var phase = Phase.idle
    private var start: TimeInterval = 0
}

// MARK: - Update Menu action

extension ShortcutManager {
    /// Update shortcut menu
    func updateMenu(_ action: ShortcutAction) {
        let shortcutTitle = I18nHelper.localizedString(action.title)
        let menuTitle = I18nHelper.localizedString("shortcut")
        let shortcutMenu = NSApp.mainMenu?.items.first(where: { $0.title == menuTitle })
        let menuItem = shortcutMenu?.submenu?.items.first(where: { $0.title == shortcutTitle })
        menuItem?.keyEquivalent = ""
    }
}
