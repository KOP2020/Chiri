import AppKit
@testable import Easydict
import Foundation
import Testing

@Suite("Paper layout")
struct PaperLayoutTests {
    @Test("Non-square pages retain the model order and top-left coordinates")
    func coordinates() throws {
        let fields = Data("[[6,80,80,720,120],[22,80,120,400,480],[15,100,175,220,200]]".utf8)
        let regions = try PaperLayout.decode(fields, width: 1000, height: 1600)
        #expect(regions.map(\.label) == ["doc_title", "text", "inline_formula"])
        #expect(regions.first?.rect == CGRect(x: 100, y: 160, width: 800, height: 80))
        #expect(regions[1].rect == CGRect(x: 100, y: 240, width: 400, height: 720))
        #expect(try PaperLayout.decode(Data("[]".utf8), width: 800, height: 800).isEmpty)
    }

    @Test("Malformed, unbounded and unknown detections are rejected", arguments: [
        "[[25,0,0,1,1]]", "[[-1,0,0,1,1]]", "[[0,2,0,1,1]]", "[[0,0,0,999,1]]", "[[0]]", "[[2.1,0,0,1,1]]",
    ])
    func invalid(fields: String) {
        #expect(throws: PaperLayout.Failure.self) {
            try PaperLayout.decode(Data(fields.utf8), width: 200, height: 300)
        }
    }

    @Test("RGBA input preserves orientation, color and fixed frame size")
    func rendering() throws {
        let context = try #require(CGContext(
            data: nil, width: 80, height: 100, bitsPerComponent: 8, bytesPerRow: 320,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 50, width: 80, height: 50))
        let image = try #require(context.makeImage())
        let data = try PaperLayout.render(image)
        #expect(data.count == 800 * 800 * 4)
        #expect(Array(data[32000 ..< 32003]) == [255, 0, 0])
        #expect(Array(data[1600000 ..< 1600003]) == [255, 255, 255])
    }

    @Test("A persistent layout worker handles two consecutive pages", .tags(.requiresLocalEnvironment))
    @MainActor
    func consecutivePages() async throws {
        let image = NSImage(size: NSSize(width: 720, height: 1024))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 26),
            .foregroundColor: NSColor.black,
        ]
        ("A Paper on Local Translation" as NSString).draw(at: CGPoint(x: 160, y: 910), withAttributes: style)
        image.unlockFocus()
        let rendered = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let engine = PaperLayout.shared
        let first = try await engine.detect(rendered)
        let second = try await engine.detect(rendered)
        #expect(await engine.isLoaded)
        await LocalInference.releaseIdleModels()
        #expect(await engine.isLoaded == false)
        #expect(!first.isEmpty)
        #expect(first.first?.rect.midY ?? 9999 < CGFloat(rendered.height) * 0.25)
        #expect(first == second)
    }
}
