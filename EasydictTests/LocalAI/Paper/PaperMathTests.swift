import AppKit
@testable import Easydict
import Testing

@Suite("Paper formulas and tables", .tags(.markdown, .unit))
struct PaperMathTests {
    @Test("Prices and nearby formulas leave the connecting prose translatable")
    func prices() async throws {
        let input = "Pay $10 and $1,250.50 ($x$)."
        let spans = PaperSpan.split(input)
        #expect(spans.filter(\.isMath).map(\.text) == ["$x$"])
        #expect(spans.filter(\.verbatim).map(\.text) == ["$10", "$1,250.50", "$x$"])
        #expect(PaperText.escaped(input) == input)
        let translator = PaperTranslator(translate: { marked in
            #expect(marked == "Pay {{0}} and {{1}} ({{2}}).")
            return "支付 {{0}} 和 {{1}}（{{2}}）。"
        })
        let translated = try await translator.translateParagraph(input)
        #expect(translated == "支付 $10 和 $1,250.50（$x$）。")
        #expect(PaperSpan.split(translated).filter(\.isMath).map(\.text) == ["$x$"])
        #expect(PaperText.escaped(translated) == translated)
        #expect(PaperSpan.split(#"$2+3$ and \$4"#).filter(\.isMath).map(\.text) == ["$2+3$"])
    }

    @Test("The reader typesets inequalities and evaluation of indexed functions")
    @MainActor
    func inlineFormula() {
        let text = PaperText.escaped(#"Use \(f[x](t)\) if \(x < y\)."#)
        #expect(text == #"Use $f[x](t)$ if $x \lt  y$."#)
        let renderer = MarkdownRenderer(
            baseFont: .systemFont(ofSize: 16), foregroundColor: .black, lineSpacing: 4, paragraphSpacing: 8
        )
        let rendered = renderer.render(text)
        #expect(rendered.string == "Use \u{fffc} if \u{fffc}.")
        #expect(renderer.render("支付 $10 和 $1,250.50（$x$）。").string == "支付 $10 和 $1,250.50（\u{fffc}）。")
        #expect(PaperText.escaped("![1](https://example.org/image.png)") == #"\![1]\(https://example.org/image.png)"#)
    }

    @Test("Equation numbers retain appendix prefixes, suffixes and hyphens", arguments: ["A.2", "3-4", "2.1b"])
    func equationNumbers(label: String) {
        var markdown = PaperMarkdown(quoteTranslation: true)
        let blocks = markdown.paragraphs([
            PaperBlock(page: 1, kind: .formula, text: "x=1"),
            PaperBlock(page: 1, kind: .equationNumber, text: "(\(label))"),
        ], last: true)
        #expect(blocks.map(\.text) == ["x=1 \\tag{\(label)}"])
        #expect(PaperText.equationNumber("(see Eq. 2)") == nil)
    }

    @Test("Formula text cannot embed images in Markdown readers without math support")
    func formulaLinks() {
        let text = #"![x](https://example.org/p.png) <img src="https://example.org/q.png">"#
        var markdown = PaperMarkdown(quoteTranslation: true)
        markdown.append(PaperBlock(page: 1, kind: .formula, text: text), translation: nil)
        for output in [markdown.text, PaperText.escaped("$" + text + "$")] {
            #expect(!output.contains("!["))
            #expect(!output.contains("<img"))
        }
    }

    @Test("A malformed table displays the original image instead of a partial transcription", arguments: [
        "<fcel>Header<nl>unparsed row<nl><fcel>42<nl>",
        "<fcel>Header<nl>prefix<fcel>42<nl>",
        "<fcel>Header<nl><fcel>\u{fffd}<nl>",
        "<fcel>Header<nl><ecel>42<nl>",
        "<fcel>Header<nl><nl><fcel>42<nl>",
    ])
    func malformedTable(raw: String) {
        var markdown = PaperMarkdown(quoteTranslation: true)
        let table = PaperBlock(page: 1, kind: .table, text: raw, asset: "assets/table.png")
        markdown.append(table, translation: nil)
        #expect(markdown.text == "<!-- PDF page 1 -->\n\n![Table](assets/table.png)\n\n")
    }
}
