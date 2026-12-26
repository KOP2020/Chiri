//
//  QuerySelection.swift
//  Easydict
//
//  Copyright © 2026 izual. All rights reserved.
//

import AppKit
import AXSwift
import SelectedTextKit

/// Routes automatic selection through a nonactivating icon, and shortcut selection directly
/// to a query. Both routes preserve the selection metadata used for replacement.
@MainActor
final class QuerySelection {
    // MARK: Lifecycle

    init(placement: QueryWindowPlacement) {
        self.placement = placement
    }

    // MARK: Internal

    var onQuery: ((QueryWindowType, String?, ActionType, CGRect?) -> ())?

    var iconVisible: Bool { icon.isVisible }

    func start() {
        monitor.selectionWindow = icon
        monitor.onPointerLocation = { [weak self] point in self?.placement.lastPoint = point }
        monitor.selectedTextBlock = { [weak self] _ in self?.showIcon() }
        monitor.dismissPopButtonBlock = { [weak self] in self?.icon.orderOut(nil) }
        monitor.startMonitor()
    }

    func dismissIcon() {
        guard icon.isVisible else { return }
        monitor.consumePopButtonActivation()
        icon.orderOut(nil)
    }

    func queryShortcut() {
        guard monitor.isAccessibilityEnabled(), !Screenshot.shared.isTakingScreenshot else { return }
        let type = MyConfiguration.shared.shortcutSelectTranslateWindowType
        let request = UUID()
        latestRequest = request
        let sourcePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let location = captureLocation(for: type)
        monitor.actionType = .shortcutQuery
        monitor.getSelectedTextWithCompletion { [weak self] text in
            Task { @MainActor [weak self] in
                let rect = await location?.value
                guard self?.latestRequest == request,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == sourcePID else { return }
                self?.onQuery?(type, text, .shortcutQuery, rect)
            }
        }
    }

    // MARK: Private

    private let placement: QueryWindowPlacement
    private let monitor = EventMonitor.shared
    private var latestRequest: UUID?
    private var iconLocation: Task<CGRect, Never>?
    private lazy var icon = PopButtonWindow { [weak self] in
        guard let self else { return }
        let text = monitor.selectedText
        let request = UUID()
        latestRequest = request
        let location = iconLocation
        let type = MyConfiguration.shared.mouseSelectTranslateWindowType
        dismissIcon()
        Task { @MainActor [weak self] in
            let rect = await location?.value
            guard self?.latestRequest == request else { return }
            self?.onQuery?(type, text, .autoSelectQuery, rect)
        }
    }

    nonisolated private static func selectionBounds(in pid: pid_t) -> CGRect? {
        let app = UIElement(AXUIElementCreateApplication(pid))
        app.messagingTimeout = 0.06
        guard let element = try? app.focusedUIElement() else { return nil }
        element.messagingTimeout = 0.06
        if let range = try? element.selectedTextRange(), range.length > 0,
           let rect: CGRect = try? element.parameterizedAttribute(.boundsForRangeParameterized, param: range),
           !rect.isEmpty {
            return rect
        }

        // WebKit may expose a text marker range instead of an integer range.
        var range: CFTypeRef?
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                  element.element, "AXSelectedTextMarkerRange" as CFString, &range
              ) == .success, let range,
              AXUIElementCopyParameterizedAttributeValue(
                  element.element, "AXBoundsForTextMarkerRange" as CFString, range, &result
              ) == .success, let result, CFGetTypeID(result) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(result as! AXValue, .cgRect, &rect) ? rect : nil
    }

    private func showIcon() {
        iconLocation = captureLocation(for: MyConfiguration.shared.mouseSelectTranslateWindowType)
        icon.level = .screenSaver
        icon.setFrameOrigin(placement.selectionIconOrigin(icon.frame.size))
        icon.orderFrontRegardless()
    }

    /// Capture the source before focus moves to the panel. Read AX in parallel with text extraction.
    private func captureLocation(for type: QueryWindowType) -> Task<CGRect, Never>? {
        guard placement.position(for: type) == .selection else { return nil }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? getpid()
        let pointer = monitor.selectionRelease?.location(in: pid, at: ProcessInfo.processInfo.systemUptime)
            ?? NSEvent.mouseLocation
        let screens = NSScreen.screens.map(\.frame)
        return Task.detached(priority: .userInitiated) {
            let bounds = Self.selectionBounds(in: pid)
            return QueryWindowGeometry.selectionRect(bounds: bounds, screens: screens, pointer: pointer)
        }
    }
}
