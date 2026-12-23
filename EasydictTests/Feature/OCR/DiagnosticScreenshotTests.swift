//
//  DiagnosticScreenshotTests.swift
//  EasydictTests
//
//  Created by tisfeng on 2026/12/09.
//  Copyright © 2026 izual. All rights reserved.
//

@testable import Easydict
import Foundation
import Testing

@Suite("Private diagnostic data", .tags(.unit))
struct DiagnosticScreenshotTests {
    @Test("Log exports omit previous screenshot folders and image files", arguments: [
        "app/Image",
        "app/Image/snip_image.png",
        "app/image/ocr_cropped_image.png",
        "app/Image/nested/data",
        "app/Default/snip_image_2026-12-09_10.00.00.000.PNG",
        "legacy/preview.jpeg",
    ])
    func excludesScreenshots(_ path: String) {
        #expect(LogArchiveExporter.excludesImage(path))
        #expect(!LogArchiveExporter.excludesImage("app/Default/application.log"))
    }

    @Test("Focused element diagnostics omit the original and selected text")
    func selectionSummary() {
        let info = FocusedElementInfo(
            fullText: "confidential sentence", selectedRange: CFRange(location: 0, length: 12),
            selectedText: "confidential", roleValue: "AXTextField"
        )
        #expect(!info.description.contains("confidential"))
        #expect(!info.description.contains("sentence"))
        #expect(info.description.contains("AXTextField"))
    }
}
