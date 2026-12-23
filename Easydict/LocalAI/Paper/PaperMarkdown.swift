import Foundation

// MARK: - PaperBlock

struct PaperBlock: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case title, heading, body, caption, reference, formula, table, image, equationNumber
    }

    let page: Int
    var kind: Kind
    var text: String = ""
    var asset: String?

    var shouldTranslate: Bool {
        switch kind {
        case .body, .caption, .heading, .title:
            PaperText.needsTranslation(text)
        default:
            false
        }
    }
}

// MARK: - PaperMarkdown

/// Keep the last paragraph pending so a column or page boundary needn't break a sentence.
struct PaperMarkdown {
    // MARK: Lifecycle

    init(quoteTranslation: Bool) {
        self.quoteTranslation = quoteTranslation
    }

    // MARK: Internal

    let quoteTranslation: Bool
    private(set) var text = ""

    mutating func paragraphs(_ blocks: [PaperBlock], last: Bool) -> [PaperBlock] {
        var result: [PaperBlock] = []
        for var block in blocks {
            if block.kind == .body || block.kind == .heading || block.kind == .reference {
                let heading = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if heading.range(
                    of: #"(?i)^(?:\d+\.?\s+)?(references|bibliography|works cited|参考文献)[:：]?$"#,
                    options: .regularExpression
                ) != nil {
                    references = true
                    block.kind = .heading
                } else if references, block.kind == .heading || heading.range(
                    of: #"(?i)^(?:[A-Z\d]+\.?\s+)?(appendi[xc]|supplementary|acknowledg|附录|致谢)"#,
                    options: .regularExpression
                ) != nil {
                    references = false
                    block.kind = .heading
                } else if references, block.kind == .body {
                    block.kind = .reference
                }
            }

            if var open = pending {
                if block.kind == .body, PaperText.continues(open.text, block.text) {
                    open.text = PaperText.join(open.text, block.text)
                    pending = open
                    continue
                }
                result.append(open)
                pending = nil
            }

            if block.kind == .body {
                pending = block
            } else if block.kind == .equationNumber, result.last?.kind == .formula,
                      let number = PaperText.equationNumber(block.text) {
                let index = result.count - 1
                if !result[index].text.contains(#"\tag{"#) {
                    result[index].text += " \\tag{\(number)}"
                }
            } else {
                result.append(block)
            }
        }
        if let pending, last || !PaperText.canContinue(pending.text) {
            result.append(pending)
            self.pending = nil
        }
        return result
    }

    mutating func append(_ block: PaperBlock, translation: String?) {
        if previousPage != block.page {
            previousPage = block.page
            text += "<!-- PDF page \(block.page) -->\n\n"
        }
        switch block.kind {
        case .image:
            if let asset = block.asset { text += "![Figure](\(asset))\n\n" }
        case .table:
            if let asset = block.asset {
                if let table = PaperText.table(block.text) {
                    text += table + "\n\n[Table](\(asset))\n\n"
                } else {
                    text += "![Table](\(asset))\n\n"
                }
            }
        case .formula:
            text += "$$\n\(PaperText.escapedMath(block.text))\n$$\n\n"
        default:
            let prefix = block
                .kind == .title ? "# " : (block.kind == .heading ? PaperText.headingPrefix(block.text) : "")
            text += prefix + PaperText.escaped(block.text) + "\n\n"
            if let translation, !translation.isEmpty, translation != block.text {
                let quote = quoteTranslation ? "> " : ""
                text += quote + PaperText.escaped(translation)
                    .replacingOccurrences(of: "\n", with: "\n" + quote) + "\n\n"
            }
        }
    }

    // MARK: Private

    private var previousPage = 0
    private var pending: PaperBlock?
    private var references = false
}

// MARK: - PaperText

enum PaperText {
    static func reflow(_ source: String) -> String {
        let lines = source.replacingOccurrences(of: #"\u00ad\r?\n\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{ad}", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        return lines.reduce("", join)
    }

    static func join(_ left: String, _ right: String) -> String {
        guard let last = left.last, let first = right.first else { return left + right }
        if last == "-" {
            guard first.isLowercase else { return left + right }
            let stem = left.dropLast().reversed().prefix { $0.isLetter || $0 == "-" }
            let word = String(stem.reversed())
            let keep = [
                "well",
                "non",
                "self",
                "real",
                "multi",
                "pre",
                "post",
                "cross",
                "high",
                "low",
                "semi",
                "co",
                "long",
                "short",
            ]
            if word.count > 1, !word.contains("-"), !keep.contains(word.lowercased()) {
                return left.dropLast() + right
            }
            return left + right
        }
        if (last.isIdeographic && first.isIdeographic) || "（([/".contains(last) || ",.:;!?，。；：！？、)]）".contains(first) {
            return left + right
        }
        return left + " " + right
    }

    static func canContinue(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return !".!?。？！:：;；”’\"".contains(last)
    }

    static func continues(_ left: String, _ right: String) -> Bool {
        guard let first = right.first, let last = left.last, canContinue(left) else { return false }
        return first.isLowercase || first.isIdeographic || first == "$" || right
            .hasPrefix(#"\("#) || last == "-" || last == ","
    }

    static func headingPrefix(_ text: String) -> String {
        guard let marker = text.firstMatch(of: #/^(?:[A-Z]|\d+)(?:\.\d+)*\.?\s+/#) else { return "## " }
        let levels = marker.output.trimmingCharacters(in: .whitespaces).split(separator: ".").count
        return String(repeating: "#", count: min(6, levels + 1)) + " "
    }

    static func needsTranslation(_ source: String) -> Bool {
        source.contains { $0.isLetter && !$0.isIdeographic }
    }

    static func formula(_ text: String) -> String {
        for (start, end) in [(#"\["#, #"\]"#), (#"\("#, #"\)"#), ("$$", "$$"), ("$", "$")] {
            if text.count >= start.count + end.count, text.hasPrefix(start), text.hasSuffix(end) {
                return text.dropFirst(start.count).dropLast(end.count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    static func equationNumber(_ source: String) -> String? {
        var label = formula(source)
        if label.hasPrefix("("), label.hasSuffix(")") {
            label = label.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard label.wholeMatch(of: #/[A-Za-z0-9]+(?:[.-][A-Za-z0-9]+)*/#) != nil else { return nil }
        return label
    }

    /// An empty TeX group separates an image marker in readers that interpret math as ordinary Markdown.
    static func escapedMath(_ text: String) -> String {
        text.replacingOccurrences(of: "<", with: #"\lt "#)
            .replacingOccurrences(of: "![", with: "!{}[")
    }

    /// Escape Markdown links across adjacent prose, citation and URL spans without changing TeX such as f[x](t).
    static func escaped(_ text: String) -> String {
        func literal(_ value: String) -> String {
            value.replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: "](", with: #"]\("#)
                .replacingOccurrences(of: "![", with: #"\!["#)
        }

        var result = ""
        var prose = ""
        for part in PaperSpan.split(text) {
            if part.isMath {
                let math = escapedMath(formula(part.text))
                result += literal(prose) + "$" + math + "$"
                prose = ""
            } else {
                prose += part.text
            }
        }
        return result + literal(prose)
    }

    /// Decode only rectangular OTSL tables. Spanning cells are displayed as a PNG.
    static func table(_ raw: String) -> String? {
        guard raw.contains("<fcel>"), !raw.contains("\u{fffd}"), !raw.contains("<lcel>"),
              !raw.contains("<ucel>"), !raw.contains("<xcel>"),
              raw.range(of: #"<ecel>(?!\s*(?:<fcel>|<ecel>|<nl>|$))"#, options: .regularExpression) == nil
        else { return nil }
        var lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "<nl>")
        if lines.last?.isEmpty == true { lines.removeLast() }
        var rows: [[String]] = []
        for row in lines {
            let tokens = row.replacingOccurrences(of: "<ecel>", with: "<fcel>").components(separatedBy: "<fcel>")
            guard tokens.count > 1,
                  tokens[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            rows.append(tokens.dropFirst().map {
                escaped(reflow($0)).replacingOccurrences(of: "|", with: #"\|"#)
            })
        }
        guard let first = rows.first, rows.count > 1, rows.allSatisfy({ $0.count == first.count }) else { return nil }
        var markdown = rows.map { "| " + $0.joined(separator: " | ") + " |" }
        markdown.insert("|" + String(repeating: " --- |", count: first.count), at: 1)
        return markdown.joined(separator: "\n")
    }
}

extension Character {
    fileprivate var isIdeographic: Bool {
        unicodeScalars.first?.properties.isIdeographic == true
    }
}
