//
//  AnalyticsService.swift
//  Easydict
//
//  Created by tisfeng on 2025/12/22.
//  Copyright © 2025 izual. All rights reserved.
//

import Foundation

/// Retain upstream instrumentation call sites without collecting or sending events.
enum AnalyticsService {
    static func logEvent(withName _: String, parameters _: [String: Any]?) {}
    static func logWindowAppear(_: QueryWindowType) {}
    static func logQueryService(_: QueryService) {}

    /// Returns a human-readable text length range.
    static func textLengthRange(_ text: String) -> String {
        let length = text.utf16.count
        if length <= 10 {
            return "1-10"
        } else if length <= 50 {
            return "10-50"
        } else if length <= 200 {
            return "50-200"
        } else if length <= 1000 {
            return "200-1000"
        } else if length <= 5000 {
            return "1000-5000"
        } else {
            return "5000-∞"
        }
    }
}
