//
//  SelectedTextSnapshot.swift
//  Easydict
//
//  Created by tisfeng on 2025/xx/xx.
//  Copyright © 2025 izual. All rights reserved.
//

import Foundation

// MARK: - SelectedTextSnapshot

/// Captures selected text with metadata for downstream handlers.
struct SelectedTextSnapshot {
    let text: String?
    let selectTextType: SelectionMethod
    let isEditable: Bool
}

// MARK: - SelectionRelease

/// A pointer-only fallback expires independently of the copied selection text.
struct SelectionRelease {
    let point: CGPoint
    let pid: pid_t
    let time: TimeInterval

    func location(in process: pid_t, at now: TimeInterval) -> CGPoint? {
        pid == process && (0 ... 30).contains(now - time) ? point : nil
    }
}
