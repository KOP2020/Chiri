import CoreGraphics
import Foundation
import PDFKit

// MARK: - PaperTranslator

/// All callbacks use one-based page numbers except progress's completed-page count.
struct PaperTranslator: Sendable {
    // MARK: Internal

    struct Update: Sendable {
        let completed: Int
        let total: Int
        let message: String
        var pageFraction: Double = 0
        var didPublish = false

        var fraction: Double {
            min(1, (Double(completed) + pageFraction) / Double(max(1, total)))
        }
    }

    typealias Progress = @Sendable (Update) async -> ()

    var detect: @Sendable (CGImage) async throws -> [PaperRegion] = { try await PaperLayout.shared.detect($0) }
    var recognize: @Sendable (Data, String) async throws -> String = {
        try await LocalInference.shared.recognize($0, prompt: $1, priority: false)
    }

    var translate: @Sendable (String) async throws -> String = {
        try await LocalInference.shared.translate($0, target: .simplifiedChinese, priority: false)
    }

    /// Keep the GPU fed without enqueuing a whole document. Only the parent touches the output cache.
    static func process<Input: Sendable>(
        _ items: [Input],
        operation: @escaping @Sendable (Input) async throws -> String,
        consume: (Input, String, Int) async -> ()
    ) async throws {
        try Task.checkCancellation()
        guard items.count > 1 else {
            if let item = items.first { try await consume(item, operation(item), 1) }
            return
        }
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var next = 0
            var completed = 0
            while completed < items.count {
                try Task.checkCancellation()
                while next < min(items.count, completed + LocalInference.paperSlots) {
                    let index = next
                    group.addTask { try await (index, operation(items[index])) }
                    next += 1
                }
                guard let (index, result) = try await group.next() else { break }
                completed += 1
                await consume(items[index], result, completed)
            }
        }
    }

    /// The caller supplies a dedicated output folder and keeps security-scoped URLs open until return.
    func run(
        pdf: URL,
        outputDirectory: URL,
        fast: Bool,
        quoteTranslation: Bool,
        progress: @escaping Progress
    ) async throws
        -> URL {
        try Task.checkCancellation()
        let source = try Data(contentsOf: pdf, options: .mappedIfSafe)
        guard let document = PDFDocument(data: source), !document.isLocked, document.allowsCopying,
              document.pageCount > 0 else {
            throw PaperFailure.invalidPDF
        }
        let total = document.pageCount
        let output = try PaperOutput(folder: outputDirectory, pdf: source, fast: fast)
        var markdown = PaperMarkdown(quoteTranslation: quoteTranslation)
        do {
            for index in 0 ..< total {
                try Task.checkCancellation()
                let blocks: [PaperBlock]
                if let cached = output.recognizedPage(at: index) {
                    blocks = cached
                } else {
                    let message = String(localized: "paper.layout", defaultValue: "Analyzing layout")
                    await progress(Update(completed: index, total: total, message: message))
                    guard let page = document.page(at: index) else { throw PaperFailure.failedPage }
                    let rendered = try PaperPage(page: page, number: index + 1)
                    blocks = try await rendered.read(using: self, output: output, fast: fast) { current, count in
                        let step = String(localized: "paper.reading", defaultValue: "Reading text")
                        await progress(Update(
                            completed: index, total: total, message: "\(step) · \(current)/\(count)",
                            pageFraction: 0.5 * Double(current - 1) / Double(count)
                        ))
                    }
                    output.cache(page: blocks)
                }
                let final = index + 1 == total
                let paragraphs = markdown.paragraphs(blocks, last: final)
                var seen = Set<String>()
                let pending = paragraphs.compactMap { paragraph -> String? in
                    guard paragraph.shouldTranslate, output.cachedTranslation(for: paragraph.text) == nil,
                          seen.insert(paragraph.text).inserted else { return nil }
                    return paragraph.text
                }
                let step = String(localized: "paper.translating", defaultValue: "Translating paragraphs")
                func report(_ done: Int) async {
                    guard done < pending.count else { return }
                    await progress(Update(
                        completed: index, total: total, message: "\(step) · \(done + 1)/\(pending.count)",
                        pageFraction: 0.5 + 0.5 * Double(done) / Double(pending.count)
                    ))
                }
                await report(0)
                try await Self.process(pending, operation: { try await translateParagraph($0) }) { text, result, done in
                    output.cache(translation: result, for: text)
                    await report(done)
                }
                for paragraph in paragraphs {
                    let translation = paragraph.shouldTranslate ? output.cachedTranslation(for: paragraph.text) : nil
                    markdown.append(paragraph, translation: translation)
                }
                try Task.checkCancellation()
                if try output.publish(markdown.text, completed: index + 1, final: final) {
                    let message = final ? String(localized: "paper.finished", defaultValue: "Translation complete") : ""
                    await progress(Update(completed: index + 1, total: total, message: message, didPublish: true))
                }
            }
        } catch {
            // A cancellation should retain already recognized pages and translated paragraphs.
            try output.persist()
            throw error
        }
        return output.markdown
    }

    /// Preserve inline math and citations. Retry only the prose if the model changes a marker.
    func translateParagraph(_ source: String) async throws -> String {
        let parts = PaperSpan.split(source)
        guard parts.contains(where: { !$0.verbatim && PaperText.needsTranslation($0.text) }) else { return source }
        let protected = parts.filter(\.verbatim)
        guard !protected.isEmpty else { return try await translateProse(source) }

        if !parts.contains(where: { !$0.verbatim && $0.text.contains("{{") }) {
            var index = 0
            let marked = parts.map { part in
                guard part.verbatim else { return part.text }
                defer { index += 1 }
                return "{{\(index)}}"
            }.joined()
            let response = try await translateProse(marked)
            let markers = response.matches(of: #/\{\{[^{}]*\}\}/#)
            let expected = protected.indices.map { "{{\($0)}}" }
            if markers.map({ String($0.output) }) == expected {
                var result = ""
                var cursor = response.startIndex
                for (marker, span) in zip(markers, protected) {
                    result += response[cursor ..< marker.range.lowerBound] + span.text
                    cursor = marker.range.upperBound
                }
                return result + response[cursor...]
            }
        }

        var result = ""
        for part in parts {
            if part.verbatim || !PaperText.needsTranslation(part.text) {
                result += part.text
            } else {
                let input = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if part.text.first?.isWhitespace == true { result += " " }
                result += try await translateProse(input)
                if part.text.last?.isWhitespace == true { result += " " }
            }
        }
        return result
    }

    // MARK: Private

    private func translateProse(_ text: String) async throws -> String {
        var result = ""
        for part in PaperSpan.chunks(text) {
            try Task.checkCancellation()
            let translated: String
            do {
                translated = try await translate(part).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch LocalInference.Failure.contextLengthExceeded {
                guard part.count > 1 else { throw LocalInference.Failure.contextLengthExceeded }
                let midpoint = part.index(part.startIndex, offsetBy: part.count / 2)
                let first = try await translateProse(String(part[..<midpoint]))
                let second = try await translateProse(String(part[midpoint...]))
                translated = PaperText.join(first, second)
            }
            guard !translated.isEmpty else { throw PaperFailure.emptyTranslation }
            result = PaperText.join(result, translated)
        }
        return result
    }
}

// MARK: - PaperSpan

struct PaperSpan {
    let text: String
    let verbatim: Bool

    var isMath: Bool {
        verbatim && (text.hasPrefix(#"\("#) || text.hasPrefix(#"\["#) || (text.first == "$" && text.last == "$"))
    }

    static func split(_ source: String) -> [PaperSpan] {
        // A closing dollar cannot follow whitespace or introduce a price, as in "$5 and $10".
        let pattern = [
            #"\\\(.*?\\\)|\\\[.*?\\\]"#,
            #"(?<!\\)\$\$(?:\\.|[^$\\])+\$\$"#,
            #"(?<![\\\d])\$(?![\s$])(?:\\.|[^$\\])+(?<![\s\p{Ps}])\$(?!\d)"#,
            #"(?:\\)?\$\d+(?:,\d{3})*(?:\.\d+)?"#,
            #"\[\d+[a-z]?(?:\s*[-–,;]\s*\d+[a-z]?)*\]"#,
            #"\([A-Z][^()\n]{0,90}?\b(?:19|20)\d{2}[a-z]?\)"#,
            #"https?://[^\s<>]+|\x60[^\x60]+\x60"#,
        ].joined(separator: "|")
        var cursor = source.startIndex
        var spans: [PaperSpan] = []
        while let range = source.range(of: pattern, options: .regularExpression, range: cursor ..< source.endIndex) {
            if cursor < range.lowerBound {
                spans.append(PaperSpan(text: String(source[cursor ..< range.lowerBound]), verbatim: false))
            }
            spans.append(PaperSpan(text: String(source[range]), verbatim: true))
            cursor = range.upperBound
        }
        if cursor < source.endIndex {
            spans.append(PaperSpan(text: String(source[cursor...]), verbatim: false))
        }
        return spans
    }

    /// Leave headroom for translated text and instructions, preferring complete sentences.
    static func chunks(_ source: String, byteLimit: Int = 1500) -> [String] {
        var rest = source[...]
        var result: [String] = []
        while !rest.isEmpty {
            var boundary = rest.startIndex
            var sentence: String.Index?
            var word: String.Index?
            var bytes = 0
            while boundary < rest.endIndex {
                let next = rest[boundary]
                bytes += next.utf8.count
                if bytes > byteLimit, boundary != rest.startIndex { break }
                rest.formIndex(after: &boundary)
                if bytes >= byteLimit / 2 {
                    if ".!。！？?;；".contains(next) { sentence = boundary }
                    if next.isWhitespace { word = boundary }
                }
            }
            if boundary != rest.endIndex { boundary = sentence ?? word ?? boundary }
            let piece = String(rest[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.append(piece) }
            rest = rest[boundary...]
        }
        return result
    }
}
