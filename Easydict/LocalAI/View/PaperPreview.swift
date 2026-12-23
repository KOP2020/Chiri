import AppKit
import ImageIO
import SFSafeSymbols
import SwiftUI

// MARK: - PaperPreview

/// An export can be read before the remaining pages finish. Only the visible page renders math and figures.
struct PaperPreview: View {
    // MARK: Internal

    let url: URL

    @ObservedObject var job: PaperJob

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { index -= 1 } label: { Image(systemSymbol: .chevronLeft) }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(index == 0)
                Picker("paper.page", selection: $index) {
                    ForEach(pages.indices, id: \.self) { number in
                        Text(verbatim: "\(pages[number].number) / \(pages.last?.number ?? 1)").tag(number)
                    }
                }
                .labelsHidden().frame(width: 96)
                Button { index += 1 } label: { Image(systemSymbol: .chevronRight) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(index + 1 >= pages.count)
                Spacer()
                Button { size -= 1 } label: { Image(systemSymbol: .minusMagnifyingglass) }
                    .disabled(size <= 12)
                Button { size += 1 } label: { Image(systemSymbol: .plusMagnifyingglass) }
                    .disabled(size >= 26)
                Button("paper.open") { NSWorkspace.shared.open(url) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if pages.indices.contains(index) {
                PaperPreviewText(
                    page: pages[index], root: url.deletingLastPathComponent(),
                    size: CGFloat(min(26, max(12, size))), theme: colorScheme
                )
                .frame(maxWidth: 880)
            } else if let loadError {
                Text(verbatim: loadError).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: job.result == url ? job.previewVersion : -1) {
            do {
                let content = try await PaperPreviewPage.read(url)
                try Task.checkCancellation()
                if index >= content.count { index = 0 }
                pages = content
                loadError = nil
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
    }

    // MARK: Private

    @State private var pages: [PaperPreviewPage] = []
    @State private var index = 0
    @State private var loadError: String?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("localAI.paper.fontSize") private var size = 16
}

// MARK: - PaperPreviewPage

struct PaperPreviewPage: Equatable, Sendable {
    let number: Int
    let body: String

    static func read(_ url: URL) async throws -> [Self] {
        let markdown = try String(contentsOf: url, encoding: .utf8)
        return pages(markdown)
    }

    static func pages(_ markdown: String) -> [Self] {
        var pages: [Self] = []
        var current = 1
        var body = ""
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            if let marker = line.wholeMatch(of: #/<!-- PDF page ([0-9]+) -->/#), let number = Int(marker.1) {
                if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pages.append(Self(number: current, body: body))
                }
                current = number
                body = ""
            } else {
                body += line + "\n"
            }
        }
        if pages.isEmpty || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pages.append(Self(number: current, body: body))
        }
        return pages
    }

    /// Only open files the exporter could have written. A user-edited link cannot request an arbitrary file.
    static func localFigure(_ line: String, root: URL) -> URL? {
        guard let match = line.wholeMatch(of: #/!\[(?:Figure|Table)\]\(assets/([a-f0-9]{64}\.png)\)/#) else {
            return nil
        }
        let directory = root.resolvingSymlinksInPath().appendingPathComponent("assets", isDirectory: true)
        let file = directory.appendingPathComponent(String(match.1))
        guard file.resolvingSymlinksInPath().standardizedFileURL == file.standardizedFileURL,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }
}

// MARK: - PaperPreviewText

private struct PaperPreviewText: NSViewRepresentable {
    let page: PaperPreviewPage
    let root: URL
    let size: CGFloat
    let theme: ColorScheme

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = ReadingTextView(frame: NSRect(x: 0, y: 0, width: 680, height: 80))
        view.isEditable = false
        view.isSelectable = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 34, height: 22)
        view.usesFindBar = true
        view.drawsBackground = false
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ReadingTextView else { return }
        let reset = view.page?.number != page.number
        guard view.page != page || view.pointSize != size || view.theme != theme else { return }
        view.page = page
        view.pointSize = size
        view.root = root
        view.theme = theme
        view.updateDisplayedText()
        if reset { view.scrollToBeginningOfDocument(nil) }
    }
}

// MARK: - ReadingTextView

private final class ReadingTextView: MarkdownLabel {
    // MARK: Internal

    var page: PaperPreviewPage?
    var root: URL?
    var pointSize: CGFloat = 16
    var theme: ColorScheme?

    override func updateDisplayedText() {
        guard let page, let root else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let renderer = MarkdownRenderer(
                baseFont: .systemFont(ofSize: pointSize), foregroundColor: .labelColor, lineSpacing: 6,
                paragraphSpacing: 12
            )
            let content = NSMutableAttributedString()
            for block in page.body.components(separatedBy: "\n\n") {
                let text = block.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if let url = PaperPreviewPage.localFigure(text, root: root), let attachment = Self.figure(url) {
                    content.append(attachment)
                } else if text.wholeMatch(of: #/\[Table\]\(assets/[a-f0-9]{64}\.png\)/#) == nil {
                    let paragraph = renderer.render(text)
                    if text.hasPrefix("> ") {
                        let translation = NSMutableAttributedString(attributedString: paragraph)
                        translation.addAttribute(
                            .foregroundColor, value: NSColor.labelColor.withAlphaComponent(0.82),
                            range: NSRange(location: 0, length: translation.length)
                        )
                        content.append(translation)
                    } else {
                        content.append(paragraph)
                    }
                } else {
                    continue
                }
                if !content.string.hasSuffix("\n") {
                    content.append(NSAttributedString(
                        string: "\n",
                        attributes: [.font: NSFont.systemFont(ofSize: pointSize)]
                    ))
                }
            }
            content.removeAttribute(.link, range: NSRange(location: 0, length: content.length))
            textStorage?.setAttributedString(content)
        }
        needsDisplay = true
    }

    // MARK: Private

    private static func figure(_ url: URL) -> NSAttributedString? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1440,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let scale = min(1, 486 / CGFloat(image.width), 580 / CGFloat(image.height))
        let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(cgImage: image, size: size)
        attachment.bounds = NSRect(origin: .zero, size: size)
        let result = NSMutableAttributedString(attachment: attachment)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = 14
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        return result
    }
}
