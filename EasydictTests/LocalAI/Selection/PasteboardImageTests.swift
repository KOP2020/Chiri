import AppKit
@testable import Easydict
import Testing
import UniformTypeIdentifiers

@Suite("Clipboard OCR image sources")
@MainActor
struct PasteboardImageTests {
    // MARK: Internal

    @Test("A remote URL alone is not an image")
    func remoteURL() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.writeObjects([linkedItem()]))
        #expect(board.image == nil)
    }

    @Test("A copied SVG can share the clipboard with its source URL")
    func linkedVector() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = linkedItem()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="6"><rect width="8" height="6"/></svg>"#
        item.setData(Data(svg.utf8), forType: .init(UTType.svg.identifier))
        try #require(board.writeObjects([item]))
        #expect(board.image?.size == NSSize(width: 8, height: 6))
    }

    @Test("An empty TIFF representation does not hide a valid JPEG beside a URL")
    func linkedJPEG() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = linkedItem()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 3,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let bytes = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        item.setData(Data(), forType: .tiff)
        item.setData(bytes, forType: .init(UTType.jpeg.identifier))
        try #require(board.writeObjects([item]))
        #expect(board.image?.size == NSSize(width: 2, height: 3))
    }

    // MARK: Private

    private func linkedItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString("https://example.invalid/image", forType: .URL)
        return item
    }
}
