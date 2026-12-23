import AppKit
@testable import Easydict
import Foundation
import os
import Testing

@Suite("LocalInference", .serialized)
struct LocalInferenceTests {
    // MARK: Internal

    @Test("A warning shortens idle time without starting a new two-minute countdown")
    func translationDeadlines() {
        let model = LocalInference.Model.translation
        let start = ContinuousClock.now
        let warning = model.idleDeadline(since: start, seconds: model.defaultIdleSeconds, pressure: .warning)
        #expect(warning.instant == start + .seconds(120))
        #expect(warning.reason == .memoryWarning)
        let recovered = model.idleDeadline(since: start, seconds: model.defaultIdleSeconds, pressure: .normal)
        #expect(recovered.instant == start + .seconds(600))
        #expect(recovered.reason == .idleTimeout)
        let shorter = model.idleDeadline(since: start, seconds: 60, pressure: .warning)
        #expect(shorter.instant == start + .seconds(60))
        #expect(shorter.reason == .idleTimeout)
    }

    @Test("OCR releases on a warning and critical pressure releases both models")
    func immediateRelease() {
        let start = ContinuousClock.now
        let ocr = LocalInference.Model.ocr
        #expect(ocr.defaultIdleSeconds == 60)
        #expect(ocr.idleDeadline(since: start, seconds: 60, pressure: .warning).instant == start)
        for model in LocalInference.Model.allCases {
            let release = model.idleDeadline(since: start, seconds: 600, pressure: [.warning, .critical])
            #expect(release.instant == start)
            #expect(release.reason == .memoryCritical)
        }
    }

    @Test("Only the retired sub-minute options migrate, including on a repeated launch")
    func migrateSettings() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let text = LocalInference.translationIdleKey
        let ocr = LocalInference.ocrIdleKey
        for seconds in [15, 30, 60, 120, 300, 600, 900, 1200, 1800, 2700] {
            defaults.set(seconds, forKey: text)
            defaults.set(seconds, forKey: ocr)
            LocalInference.migrateIdleSettings(in: defaults)
            LocalInference.migrateIdleSettings(in: defaults)
            #expect(defaults.integer(forKey: text) == max(60, seconds))
            #expect(defaults.integer(forKey: ocr) == max(60, seconds))
        }
    }

    @Test("Each model request carries its own input without chat history or prompt reuse")
    func requestIsolation() throws {
        let inputs: [LocalInferenceClient.Input] = [
            .translation(text: "Lunar orbit", target: "中文"),
            .ocr(png: Data([42]), prompt: "OCR:"),
        ]
        for input in inputs {
            let payload = try input.encoded()
            let json = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
            #expect(json["cache_prompt"] as? Bool == false)
            let messages = try #require(json["messages"] as? [[String: Any]])
            #expect(messages.count == 1)
            #expect(messages.first?["role"] as? String == "user")
            switch input.model {
            case .translation:
                let prompt = try #require(messages.first?["content"] as? String)
                #expect(prompt.contains("Lunar orbit"))
            case .ocr:
                let content = try #require(messages.first?["content"] as? [[String: Any]])
                #expect(content.count == 2)
                #expect(content.first?["type"] as? String == "image_url")
                #expect(content.last?["text"] as? String == "OCR:")
            }
        }
    }

    @Test("Streaming deltas deliver accumulated text and require a complete response")
    func cumulativeText() throws {
        var stream = LocalInferenceClient.Stream()
        let updates = OSAllocatedUnfairLock(initialState: [String]())
        for line in [
            ": keep-alive",
            #"data: {"choices":[{"delta":{"role":"assistant","content":null}}]}"#,
            #"data: {"choices":[{"delta":{"content":"超新"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"星\n2026"}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
        ] {
            let value = try stream.consume(line) { text in updates.withLock { $0.append(text) } }
            #expect(value == nil)
        }
        #expect(updates.withLock { $0 } == ["超新", "超新星\n2026"])
        let result = try stream.consume("data: [DONE]")
        #expect(result == "超新星\n2026")
    }

    @Test("Truncated output and oversized input both request a smaller chunk")
    func contextLimit() {
        var stream = LocalInferenceClient.Stream()
        #expect(throws: LocalInference.Failure.contextLengthExceeded) {
            _ = try stream.consume(#"data: {"choices":[{"finish_reason":"length","delta":{}}]}"#)
        }
        let json = #"{"error":{"type":"exceed_context_size_error","n_prompt_tokens":8567,"n_ctx":8192}}"#
        #expect(LocalInferenceClient.Stream.failure(for: Data(json.utf8)) == .contextLengthExceeded)
    }

    @Test("Incomplete or invalid streams never count as final translations", arguments: [
        "data: [DONE]",
        "data: {",
        #"data: {"choices":[{"finish_reason":"error","delta":{}}]}"#,
    ])
    func interruptedStream(line: String) throws {
        var stream = LocalInferenceClient.Stream()
        _ = try stream.consume(#"data: {"choices":[{"delta":{"content":"partial"}}]}"#)
        #expect(throws: LocalInference.Failure.interrupted) {
            _ = try stream.consume(line)
        }
    }

    @Test(
        "A cancelled selection does not affect the next Hy-MT translation",
        .tags(.integration, .requiresLocalEnvironment)
    )
    func localTranslation() async throws {
        let engine = LocalInference.shared
        let previous = Task {
            try await engine.translate("The forest is full of trees.", target: "中文") { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await previous.value }

        let updates = OSAllocatedUnfairLock(initialState: [String]())
        let result = try await engine.translate("The Moon orbits Earth.", target: "中文") { text in
            updates.withLock { $0.append(text) }
        }
        await engine.release()
        #expect(result.contains("月"))
        #expect(result.contains("地球"))
        #expect(!result.contains("森林"))
        let text = updates.withLock { $0.last?.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(text == result)
    }

    @Test(
        "A warm selection worker can run two paper requests without mixing outputs",
        .tags(.integration, .requiresLocalEnvironment), .timeLimit(.minutes(1))
    )
    func paperSlots() async throws {
        let engine = LocalInference.shared
        await engine.release()
        _ = try await engine.translate("Sunlight.", target: "中文")
        async let first = engine.translate("The Moon orbits Earth.", target: "中文", priority: false)
        async let second = engine.translate("An apple is a fruit.", target: "中文", priority: false)
        let (moon, apple) = try await (first, second)
        #expect(moon.contains("月") && !moon.contains("苹果"))
        #expect(apple.contains("苹果") && !apple.contains("月"))
        let selection = try await engine.translate("The ocean.", target: "中文")
        #expect(selection.contains("海"))
        await engine.release(reason: .paperEnded)
        #expect(await engine.status().translation == .unloaded)
    }

    @MainActor
    @Test(
        "Memory pressure retains recent translations and releases OCR",
        .tags(.integration, .requiresLocalEnvironment)
    )
    func pressureTransitions() async throws {
        let engine = LocalInference.shared
        let translation = try await engine.translate("The Moon orbits Earth.", target: "中文")
        #expect(translation.contains("月"))
        let text = try await engine.recognize(makeImage())
        #expect(text.contains("2026"))
        await engine.memoryPressureChanged(.warning)
        let warning = await engine.status()
        #expect(warning.translation == .ready)
        #expect(warning.ocr == .unloaded)
        await engine.memoryPressureChanged(.normal)
        #expect(await engine.status().translation == .ready)
        await engine.memoryPressureChanged(.critical)
        #expect(await engine.status().translation == .unloaded)
        await engine.memoryPressureChanged(.normal)
    }

    @MainActor
    @Test("PaddleOCR reads pixels supplied in memory", .tags(.integration, .requiresLocalEnvironment))
    func localOCR() async throws {
        let png = try makeImage()
        let text = try await LocalInference.shared.recognize(png)
        await LocalInference.shared.release()
        #expect(text.contains("2026"))
        #expect(await LocalInference.shared.status().ocr == .unloaded)
    }

    // MARK: Private

    @MainActor
    private func makeImage() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 560, pixelsHigh: 120,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 560, height: 120).fill()
        ("Moon landing 2026" as NSString).draw(at: NSPoint(x: 25, y: 30), withAttributes: [
            .font: NSFont.systemFont(ofSize: 50),
            .foregroundColor: NSColor.black,
        ])
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}
