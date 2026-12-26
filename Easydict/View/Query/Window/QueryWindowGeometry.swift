//
//  QueryWindowGeometry.swift
//  Easydict
//
//  Copyright © 2026 izual. All rights reserved.
//

import AppKit

// MARK: - QueryWindowGeometry

/// AppKit uses screen coordinates with a bottom-left origin. Query windows grow from their top-left corner.
enum QueryWindowGeometry {
    @MainActor
    static var mouseScreen: NSScreen? { screen(at: NSEvent.mouseLocation) }

    /// AX reports global points from the primary screen's top-left, even on secondary displays.
    static func selectionRect(bounds: CGRect?, screens: [CGRect], pointer: CGPoint) -> CGRect {
        let fallback = CGRect(x: pointer.x, y: pointer.y - 6, width: 1, height: 12)
        guard let bounds, let primary = screens.first,
              bounds.width > 0, bounds.height > 0, bounds.minX.isFinite, bounds.maxX.isFinite,
              bounds.minY.isFinite, bounds.maxY.isFinite else { return fallback }
        let rect = CGRect(x: bounds.minX, y: primary.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
        let parts = screens.map { $0.intersection(rect) }.filter { !$0.isEmpty }
        return parts.max { $0.width * $0.height < $1.width * $1.height } ?? fallback
    }

    static func fitting(_ frame: CGRect, in visible: CGRect) -> CGRect {
        var result = frame
        result.size.width = min(frame.width, visible.width)
        result.origin.x = min(max(frame.minX, visible.minX), visible.maxX - result.width)
        let maxY = visible.maxY - frame.height
        if frame.height <= visible.height {
            result.origin.y = min(max(frame.minY, visible.minY), maxY)
        } else {
            result.origin.y = maxY
        }
        return result
    }

    static func topLeft(_ frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX, y: frame.maxY)
    }

    @MainActor
    static func screen(at point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }

    @MainActor
    static func screen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
    }
}

// MARK: - SelectionPlacement

/// Choose a side once per query. Streamed results grow away from the source text.
struct SelectionPlacement {
    // MARK: Lifecycle

    init(selection: CGRect, windowWidth: CGFloat, visible: CGRect, inputHeight: CGFloat) {
        let gap: CGFloat = 10
        let below = max(0, selection.minY - gap - visible.minY)
        let above = max(0, visible.maxY - selection.maxY - gap)
        // Allow for the language bar and the first lines of translation when choosing a side.
        let minimum = min(visible.height * 0.6, max(240, inputHeight + 140))
        let preferred = max(minimum, min(320, visible.height * 0.4))
        let width = min(windowWidth, visible.width)
        let x = min(max(selection.minX, visible.minX), visible.maxX - width)
        if below >= preferred || (above < preferred && below >= above && below >= minimum) {
            self.region = CGRect(x: x, y: visible.minY, width: width, height: below)
            self.growsUp = false
        } else if above >= preferred || (above > below && above >= minimum) {
            self.region = CGRect(x: x, y: visible.maxY - above, width: width, height: above)
            self.growsUp = true
        } else if selection.maxX + gap + width <= visible.maxX || selection.minX - gap - width >= visible.minX {
            let right = selection.maxX + gap
            let sideX = right + width <= visible.maxX ? right : selection.minX - gap - width
            let top = max(selection.maxY, visible.minY + preferred)
            self.region = CGRect(x: sideX, y: visible.minY, width: width, height: top - visible.minY)
            self.growsUp = false
        } else {
            // A selection can cover nearly the entire screen. Keep the panel usable.
            self.growsUp = above > below
            let height = min(visible.height, max(240, above, below))
            self.region = CGRect(x: x, y: growsUp ? visible.maxY - height : visible.minY, width: width, height: height)
        }
    }

    // MARK: Internal

    let region: CGRect
    let growsUp: Bool

    /// Use the stable space around the selection, not the panel height that changes with every result.
    func inputHeightLimit(maximumWindowHeight: CGFloat) -> CGFloat {
        floor(min(region.height, maximumWindowHeight) / 3)
    }

    func frame(height: CGFloat, in visible: CGRect) -> CGRect {
        let fittedHeight = min(height, region.height, visible.height)
        let y = growsUp ? region.minY : region.maxY - fittedHeight
        return QueryWindowGeometry.fitting(
            CGRect(x: region.minX, y: y, width: region.width, height: fittedHeight),
            in: visible
        )
    }
}
