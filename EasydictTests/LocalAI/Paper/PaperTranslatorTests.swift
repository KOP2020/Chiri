import CoreText
@testable import Easydict
import Foundation
import os
import PDFKit
import Testing

@Suite("Paper translation", .tags(.utilities, .unit))
struct PaperTranslatorTests {
    // MARK: Internal

    @Test("Line breaks and page boundaries preserve complete paragraphs")
    func paragraphBoundaries() {
        #expect(PaperText.reflow("Trans-\nlation with well-\nknown state-of-the-\nart models.") ==
            "Translation with well-known state-of-the-art models.")
        #expect(PaperText.reflow("soft\u{ad}\nhyphen") == "softhyphen")
        #expect(PaperText.reflow("中文\n段落") == "中文段落")
        var markdown = PaperMarkdown(quoteTranslation: true)
        let first = markdown.paragraphs([
            PaperBlock(page: 1, kind: .body, text: "A complete sentence."),
            PaperBlock(page: 1, kind: .body, text: "The model trans-"),
        ], last: false)
        #expect(first.map(\.text) == ["A complete sentence."])
        let rest = markdown.paragraphs([
            PaperBlock(page: 2, kind: .body, text: "lates locally."),
            PaperBlock(page: 2, kind: .heading, text: "References"),
            PaperBlock(page: 2, kind: .body, text: "[1] A. Reader, 2025."),
            PaperBlock(page: 2, kind: .heading, text: "Appendix A"),
            PaperBlock(page: 2, kind: .body, text: "New material."),
        ], last: true)
        #expect(rest.map(\.shouldTranslate) == [true, true, false, true, true])
        #expect(rest.first?.text == "The model translates locally.")
        #expect(rest.first?.page == 1)
    }

    @Test("Math, citations and links survive damaged translation markers")
    func protectText() async throws {
        let source = #"See \(x^2+y^2\) and $E=mc^2$ [2–4, 8] (Lee et al., 2025) https://example.org"#
        let engine = PaperTranslator(translate: { text in
            if text.contains("{{") { return "丢失标记" }
            return text == "See" ? "见" : "和"
        })
        let result = try await engine.translateParagraph(source)
        #expect(result == #"见 \(x^2+y^2\) 和 $E=mc^2$ [2–4, 8] (Lee et al., 2025) https://example.org"#)
        let tagged = PaperTranslator(translate: { "译 " + $0 })
        #expect(try await tagged.translateParagraph(source) == "译 " + source)
    }

    @Test("Large paragraphs and context-limit retries retain every character")
    func chunking() async throws {
        let text = String(repeating: "Cold starts take longer. ", count: 300) + "Final sentence."
        let chunks = PaperSpan.chunks(text)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.utf8.count <= 1500 })
        #expect(chunks.joined(separator: " ") == text)
        let engine = PaperTranslator(translate: { input in
            if input.count > 550 { throw LocalInference.Failure.contextLengthExceeded }
            return input.uppercased()
        })
        let translated = try await engine.translateParagraph(text)
        #expect(translated.filter { !$0.isWhitespace } == text.uppercased().filter { !$0.isWhitespace })
    }

    @Test("Table cells, formula delimiters and image links use portable Markdown")
    func scientificMarkdown() {
        let table = "<fcel>Model<fcel>Speed<nl><fcel>Alpha<fcel>25<nl><fcel>Beta<ecel><nl>"
        #expect(PaperText.table(table) == "| Model | Speed |\n| --- | --- |\n| Alpha | 25 |\n| Beta |  |")
        #expect(PaperText.table("<fcel>A<lcel><nl><fcel>B<fcel>C<nl>") == nil)
        #expect(PaperText.formula(#"\[ E=mc^{2} \]"#) == "E=mc^{2}")
        #expect(PaperText.escaped(#"Take \( x < y \)."#) == #"Take $x \lt  y$."#)
        #expect(PaperText.headingPrefix("3.1. Method") == "### ")
        #expect(PaperText.continues("The original sequence", #"\(x[n]\) can be recovered."#))
        var markdown = PaperMarkdown(quoteTranslation: true)
        let blocks = markdown.paragraphs([
            PaperBlock(page: 1, kind: .formula, text: "x=1"),
            PaperBlock(page: 1, kind: .equationNumber, text: "(2)"),
            PaperBlock(page: 1, kind: .image, asset: "assets/figure.png"),
            PaperBlock(page: 1, kind: .caption, text: "Figure 1."),
        ], last: true)
        for block in blocks { markdown.append(block, translation: block.shouldTranslate ? "图 1。" : nil) }
        #expect(markdown.text.contains("$$\nx=1 \\tag{2}\n$$"))
        #expect(markdown.text.contains("![Figure](assets/figure.png)"))
        #expect(markdown.text.contains("Figure 1.\n\n> 图 1。"))
        #expect(!PaperText.escaped("![Tracking](https://example.org/image.jpg)").contains("](https:"))
    }

    @Test("Fast mode reads each column from the correct PDF coordinates")
    func columns() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try samplePDF(in: directory, pages: 1)
        let engine = PaperTranslator(
            detect: { image in
                let width = CGFloat(image.width)
                let height = CGFloat(image.height)
                return [
                    PaperRegion(label: "header", rect: CGRect(x: 0, y: 0, width: width, height: 10)),
                    PaperRegion(
                        label: "text",
                        rect: CGRect(x: 0, y: height * 0.17, width: width / 2, height: height * 0.04)
                    ),
                    PaperRegion(
                        label: "text",
                        rect: CGRect(x: width / 2, y: height * 0.17, width: width / 2, height: height * 0.04)
                    ),
                ]
            },
            recognize: { _, _ in throw PaperFailure.failedPage },
            translate: { "译 " + $0 }
        )
        let output = directory.appendingPathComponent("export")
        let fractions = OSAllocatedUnfairLock(initialState: [Double]())
        let url = try await engine
            .run(pdf: file, outputDirectory: output, fast: true, quoteTranslation: true) { update in
                fractions.withLock { $0.append(update.fraction) }
            }
        let values = fractions.withLock { $0 }
        #expect(values == values.sorted())
        #expect(values.contains { $0 > 0 && $0 < 1 })
        #expect(values.last == 1)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("Left column.\n\n> 译 Left column.\n\nRight column.\n\n> 译 Right column."))
        #expect(!PaperPage.usable("garbled\u{fffd}", area: 0))
        #expect(!PaperPage.usable("\u{e013}", area: 0))
        #expect(!PaperPage.usable("Doll´ ar, P.", area: 0))
        #expect(PaperPage.usable("Dollár, P.", area: 0))
        #expect(!PaperPage.usable("x[n] can be recovered.", area: 10_000))
        #expect(!PaperPage.usable("one", area: 100_000))
    }

    @Test(
        "Independent paragraphs finish out of order, translate once and publish in reading order",
        .timeLimit(.minutes(1))
    )
    func parallelParagraphs() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try samplePDF(in: directory, pages: 1)
        let (ready, signal) = AsyncStream<()>.makeStream()
        defer { signal.finish() }
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let engine = PaperTranslator(
            detect: { image in
                let half = CGFloat(image.width) / 2
                return [0, 1, 0].map { column in
                    PaperRegion(label: "text", rect: CGRect(x: CGFloat(column) * half, y: 383, width: half, height: 90))
                }
            },
            recognize: { _, _ in throw PaperFailure.failedPage },
            translate: { text in
                if text == "Left column." {
                    for await _ in ready { break }
                }
                calls.withLock { $0.append(text) }
                if text == "Right column." { signal.yield(()) }
                return "译 " + text
            }
        )
        let output = directory.appendingPathComponent("export")
        let url = try await engine.run(pdf: file, outputDirectory: output, fast: true, quoteTranslation: true) { _ in }
        #expect(calls.withLock { $0 } == ["Right column.", "Left column."])
        let markdown = try String(contentsOf: url, encoding: .utf8)
        #expect(markdown.components(separatedBy: "\n").filter { $0.hasPrefix(">") } == [
            "> 译 Left column.", "> 译 Right column.", "> 译 Left column.",
        ])
        _ = try await engine.run(pdf: file, outputDirectory: output, fast: true, quoteTranslation: false) { _ in }
        #expect(calls.withLock { $0.count } == 2)
    }

    @Test("Standard mode reads complete reference entries and still recognizes partial entries")
    func nativeReferences() async throws {
        let entry = "A. Reader, B. Writer. Learning from documents. In Transactions, 2026."
        #expect(PaperPage.isCompleteReference(entry))
        #expect(!PaperPage.isCompleteReference("A. Reader, 2026."))
        #expect(!PaperPage.isCompleteReference(String(entry.dropLast())))
        #expect(!PaperPage.isCompleteReference(entry.replacingOccurrences(of: "2026", with: "missing")))
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try samplePDF(in: directory, pages: 1, lines: [entry, "B. Writer"])
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let engine = PaperTranslator(
            detect: { image in
                let width = CGFloat(image.width)
                return [383, 480].map { y in
                    PaperRegion(label: "reference_content", rect: CGRect(x: 0, y: CGFloat(y), width: width, height: 88))
                }
            },
            recognize: { _, _ in
                calls.withLock { $0 += 1 }
                return "Entry from scan."
            },
            translate: { _ in throw PaperFailure.emptyTranslation }
        )
        let output = directory.appendingPathComponent("export")
        let url = try await engine.run(pdf: file, outputDirectory: output, fast: false, quoteTranslation: true) { _ in }
        #expect(calls.withLock { $0 } == 1)
        let markdown = try String(contentsOf: url, encoding: .utf8)
        #expect(markdown.contains(entry + "\n\nEntry from scan."))
    }

    @Test("Overlapping formula and reference boxes yield one copy of each item")
    func nestedLayout() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 1000)
        let body = PaperRegion(label: "text", rect: CGRect(x: 10, y: 100, width: 380, height: 150))
        let math = PaperRegion(label: "inline_formula", rect: CGRect(x: 80, y: 110, width: 45, height: 30))
        let column = PaperRegion(label: "reference", rect: CGRect(x: 400, y: 40, width: 380, height: 600))
        let entry = PaperRegion(label: "reference_content", rect: CGRect(x: 410, y: 50, width: 360, height: 200))
        let another = PaperRegion(label: "reference_content", rect: CGRect(x: 410, y: 280, width: 360, height: 300))
        let complete = PaperPage.readingRegions([body, math, column, entry, another], bounds: bounds)
        #expect(complete == [body, entry, another])
        let sparse = PaperPage.readingRegions([body, math, column, entry], bounds: bounds)
        #expect(sparse == [body, column])
        #expect(PaperPage.readingRegions([], bounds: bounds).first?.rect == bounds)
    }

    @Test("A failed OCR result keeps the actual crop and a relative image URL")
    func preservesUnrecognizedContent() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try samplePDF(in: directory, pages: 1)
        let output = directory.appendingPathComponent("export")
        let rect = CGRect(x: 95, y: 402, width: 330, height: 95)
        let engine = PaperTranslator(
            detect: { _ in
                [
                    PaperRegion(label: "text", rect: rect),
                    PaperRegion(label: "inline_formula", rect: rect.insetBy(dx: 10, dy: 10)),
                ]
            },
            recognize: { _, _ in throw LocalInference.Failure.contextLengthExceeded },
            translate: { _ in throw PaperFailure.emptyTranslation }
        )
        let url = try await engine
            .run(pdf: file, outputDirectory: output, fast: true, quoteTranslation: true) { _ in }
        let text = try String(contentsOf: url, encoding: .utf8)
        let files = try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("assets").path)
        let fileName = try #require(files.first)
        #expect(text.contains("![Figure](assets/\(fileName))"))
        #expect(files.count == 1)
    }

    @Test("An incomplete export resumes across launches and never overwrites manual edits")
    func resume() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try samplePDF(in: directory, pages: 2)
        let output = directory.appendingPathComponent("translation")
        let markdown = output.appendingPathComponent("bilingual.md")
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let engine = PaperTranslator(
            detect: { _ in [PaperRegion(label: "text", rect: CGRect(x: 20, y: 20, width: 100, height: 100))] },
            recognize: { _, prompt in
                #expect(prompt == "OCR:")
                let count = reads.withLock {
                    $0 += 1
                    return $0
                }
                if count == 2 {
                    withUnsafeCurrentTask { $0?.cancel() }
                    try Task.checkCancellation()
                }
                return count == 1 ? "First page." : "Second page."
            },
            translate: { "译 " + $0 }
        )
        let running = Task {
            try await engine
                .run(pdf: file, outputDirectory: output, fast: false, quoteTranslation: true) { _ in }
        }
        await #expect(throws: CancellationError.self) { _ = try await running.value }
        #expect(running.isCancelled)
        let partial = try String(contentsOf: markdown, encoding: .utf8)
        #expect(partial.contains("> 译 First page."))
        let url = try await engine
            .run(pdf: file, outputDirectory: output, fast: false, quoteTranslation: false) { _ in }
        let finished = try String(contentsOf: url, encoding: .utf8)
        #expect(finished.contains("First page.\n\n译 First page."))
        #expect(finished.contains("Second page.\n\n译 Second page."))
        #expect(reads.withLock { $0 } == 3)
        try "My changes".write(to: markdown, atomically: true, encoding: .utf8)
        await #expect(throws: PaperFailure.self) {
            _ = try await engine
                .run(pdf: file, outputDirectory: output, fast: false, quoteTranslation: true) { _ in }
        }
        #expect(try String(contentsOf: markdown, encoding: .utf8) == "My changes")
    }

    @Test("Unowned files, symbolic links and concurrent jobs are protected")
    func conflicts() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = Data("pdf".utf8)
        let output = directory.appendingPathComponent("export")
        let job = try PaperOutput(folder: output, pdf: source, fast: true)
        #expect(throws: PaperFailure.self) { _ = try PaperOutput(folder: output, pdf: source, fast: true) }
        #expect(throws: PaperFailure.self) { _ = try PaperOutput(folder: directory, pdf: source, fast: true) }
        let assets = output.appendingPathComponent("assets")
        try FileManager.default.createSymbolicLink(at: assets, withDestinationURL: directory)
        #expect(throws: PaperFailure.self) { _ = try job.saveImage(source) }
        try FileManager.default.createSymbolicLink(at: job.markdown, withDestinationURL: assets)
        #expect(throws: PaperFailure.self) { try job.publish("test", completed: 1, final: true) }
    }

    @Test("Changing the file or replacing the output folder stops a running job")
    func concurrentEdits() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("export")
        let job = try PaperOutput(folder: output, pdf: Data("pdf".utf8), fast: false)
        try job.publish("Generated", completed: 1, final: false)
        try "Edited".write(to: job.markdown, atomically: true, encoding: .utf8)
        #expect(throws: PaperFailure.self) { try job.publish("More", completed: 2, final: false) }
        #expect(try String(contentsOf: job.markdown, encoding: .utf8) == "Edited")
        try FileManager.default.moveItem(at: output, to: directory.appendingPathComponent("moved"))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        #expect(throws: PaperFailure.self) { try job.publish("More", completed: 2, final: true) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
    }

    @Test("A replacement export saves checkpoints without exposing a previous export as new")
    func switchMode() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = Data("paper".utf8)
        let markdown = folder.appendingPathComponent("bilingual.md")
        do {
            let export = try PaperOutput(folder: folder, pdf: pdf, fast: true)
            let published = try export.publish("Three fast pages", completed: 3, final: true)
            #expect(published)
        }
        do {
            let export = try PaperOutput(folder: folder, pdf: pdf, fast: false)
            export.cache(page: [PaperBlock(page: 1, kind: .body, text: "Standard mode.")])
            let published = try export.publish("One standard page", completed: 1, final: false)
            #expect(!published)
        }
        let resumed = try PaperOutput(folder: folder, pdf: pdf, fast: false)
        #expect(resumed.recognizedPage(at: 0)?.first?.text == "Standard mode.")
        #expect(try String(contentsOf: markdown, encoding: .utf8) == "Three fast pages")
        let final = try resumed.publish("Three standard pages", completed: 3, final: true)
        #expect(final)
        #expect(try String(contentsOf: markdown, encoding: .utf8) == "Three standard pages")
    }

    @Test("Moving a folder while pausing reports a failed checkpoint")
    func movedOnPause() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pdf = try samplePDF(in: directory, pages: 1)
        let output = directory.appendingPathComponent("pending")
        let moved = directory.appendingPathComponent("moved")
        let engine = PaperTranslator(detect: { _ in
            try FileManager.default.moveItem(at: output, to: moved)
            throw CancellationError()
        })
        await #expect(throws: PaperFailure.self) {
            _ = try await engine.run(pdf: pdf, outputDirectory: output, fast: false, quoteTranslation: true) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test("Replacing an exported image cannot silently alter a resumed paper")
    func editedAsset() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = Data("source".utf8)
        let name: String
        do {
            let export = try PaperOutput(folder: directory, pdf: data, fast: false)
            name = try export.saveImage(Data("figure".utf8))
            export.cache(page: [PaperBlock(page: 1, kind: .image, asset: name)])
            try export.persist()
        }
        let url = directory.appendingPathComponent(name)
        try Data("edited".utf8).write(to: url)
        #expect(throws: PaperFailure.self) { _ = try PaperOutput(folder: directory, pdf: data, fast: false) }
        #expect(try Data(contentsOf: url) == Data("edited".utf8))
    }

    @Test("The reader keeps PDF page numbers and accepts only generated local assets")
    func previewPages() throws {
        let pages = PaperPreviewPage.pages("<!-- PDF page 1 -->\n\nFirst\n\n<!-- PDF page 3 -->\n\nThird")
        #expect(pages.map(\.number) == [1, 3])
        #expect(pages[1].body.contains("Third"))
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let export = try PaperOutput(folder: folder, pdf: Data(), fast: false)
        let path = try export.saveImage(Data("test".utf8))
        let expected = folder.appendingPathComponent(path).resolvingSymlinksInPath()
        #expect(PaperPreviewPage.localFigure("![Figure](\(path))", root: folder) == expected)
        #expect(PaperPreviewPage.localFigure("![Figure](https://example.com/image.png)", root: folder) == nil)
        #expect(PaperPreviewPage.localFigure("![Figure](assets/../private.png)", root: folder) == nil)
        try FileManager.default.removeItem(at: expected)
        try FileManager.default.createSymbolicLink(at: expected, withDestinationURL: folder)
        #expect(PaperPreviewPage.localFigure("![Figure](\(path))", root: folder) == nil)
    }

    // MARK: Private

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func samplePDF(in directory: URL, pages: Int, lines: [String]? = nil) throws -> URL {
        let file = directory.appendingPathComponent("sample.pdf")
        var frame = CGRect(x: 0, y: 0, width: 600, height: 800)
        let context = try #require(CGContext(file as CFURL, mediaBox: &frame, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for _ in 0 ..< pages {
            context.beginPDFPage(nil)
            for (offset, text) in (lines ?? ["Left column.", "Right column."]).enumerated() {
                let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
                let string = NSAttributedString(string: text, attributes: attributes)
                context.textPosition = lines == nil
                    ? CGPoint(x: offset * 300 + 40, y: 640)
                    : CGPoint(x: 40, y: 640 - 35 * offset)
                CTLineDraw(CTLineCreateWithAttributedString(string), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return file
    }
}
