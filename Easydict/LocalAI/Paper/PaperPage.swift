import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Layout and OCR operate in top-left pixels. PDFKit selections use unrotated page points.
struct PaperPage {
    // MARK: Lifecycle

    init(page: PDFPage, number: Int) throws {
        guard let reference = page.pageRef else { throw PaperFailure.failedPage }
        let box = reference.getBoxRect(.cropBox)
        let rotated = reference.rotationAngle % 180 != 0
        let longest = max(box.width, box.height)
        guard longest.isFinite, min(box.width, box.height) > 0 else { throw PaperFailure.failedPage }
        let width = Int(((rotated ? box.height : box.width) / longest * 2250).rounded())
        let height = Int(((rotated ? box.width : box.height) / longest * 2250).rounded())
        guard let context = Self.canvas(width, height) else { throw PaperFailure.failedPage }
        // Core Graphics may center a small page at its native size. Apply the pixel scale explicitly.
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        let points = CGRect(origin: .zero, size: size)
        let scale = CGAffineTransform(scaleX: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        let transform = reference.getDrawingTransform(.cropBox, rect: points, rotate: 0, preserveAspectRatio: true)
            .concatenating(scale)
        context.concatenate(transform)
        context.drawPDFPage(reference)
        guard let rendered = context.makeImage() else { throw PaperFailure.failedPage }
        self.page = page
        self.number = number
        self.image = rendered
        self.drawingTransform = transform
    }

    // MARK: Internal

    let image: CGImage
    let number: Int

    /// PP-DocLayoutV4 can emit both a bibliography column and each entry inside it.
    /// Use the entries if they cover the column, otherwise keep the aggregate to avoid omissions.
    static func readingRegions(_ regions: [PaperRegion], bounds: CGRect) -> [PaperRegion] {
        let excluded = ["header", "header_image", "footer", "footer_image", "number"]
        let visible = regions.filter { !excluded.contains($0.label) && $0.rect.intersects(bounds) }
        if visible.isEmpty { return [PaperRegion(label: "text", rect: bounds)] }
        var ignore: Set<Int> = []
        for (index, region) in visible.enumerated() {
            let rect = region.rect
            if region.label == "inline_formula", visible.contains(where: {
                $0.label != "inline_formula" && $0.rect.contains(CGPoint(x: rect.midX, y: rect.midY))
            }) {
                ignore.insert(index)
            } else if region.label == "reference" {
                let entries = visible.indices.filter { offset in
                    let child = visible[offset]
                    return child.label == "reference_content" && rect.contains(CGPoint(
                        x: child.rect.midX,
                        y: child.rect.midY
                    ))
                }
                let coverage = entries.reduce(CGFloat.zero) { $0 + visible[$1].rect.intersection(rect).height }
                if coverage > rect.height * 0.65 {
                    ignore.insert(index)
                } else {
                    ignore.formUnion(entries)
                }
            }
        }
        return visible.indices.compactMap { ignore.contains($0) ? nil : visible[$0] }
    }

    static func usable(_ text: String, area: CGFloat) -> Bool {
        guard !text.isEmpty, CGFloat(text.count) * 8000 > area else { return false }
        guard !text.contains("\u{fffd}"), !text.contains("(cid:"), !text.contains("\u{fffc}") else { return false }
        // Some TeX PDFs extract a detached accent and a space inside a name.
        if text.contains(/[´¨ˆˇ˜˙˚˘˝¸˛]\s+\p{L}/) { return false }
        // A small expression at the edge of a paragraph can fall below the layout detector's threshold.
        if text.range(of: #"\b[A-Za-z]\[[A-Za-z0-9+\- ]{1,12}\]|[∑∫≤≥≈±→↔]"#, options: .regularExpression) != nil {
            return false
        }
        return !text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .privateUse, .unassigned:
                true
            case .control:
                !scalar.properties.isWhitespace
            default:
                false
            }
        }
    }

    /// Only trust individual bibliography entries with a year and a complete ending in standard mode.
    static func isCompleteReference(_ text: String) -> Bool {
        text.count >= 40 && text.hasSuffix(".") && text.contains(/\b(?:18|19|20)\d{2}[a-z]?\b/)
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw PaperFailure.failedPage
        }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw PaperFailure.failedPage }
        return data as Data
    }

    func read(
        using engine: PaperTranslator,
        output: PaperOutput,
        fast: Bool,
        progress: (Int, Int) async -> ()
    ) async throws
        -> [PaperBlock] {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let regions = try await engine.detect(image)
        let math = regions.filter { $0.label == "inline_formula" }
        let ordered = Self.readingRegions(regions, bounds: bounds)

        // PDFKit selections stay on the parent task. Only immutable image crops go to OCR workers.
        let slices = try ordered.map { region -> Slice in
            try Task.checkCancellation()
            let kind = Self.kind(for: region.label)
            let padding: CGFloat = kind == .image ? 12 : 4
            let rect = region.rect.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds)
            guard let crop = image.cropping(to: rect) else { throw PaperFailure.failedPage }
            let hasFormula = math.contains { $0.rect.intersects(region.rect) }
            let allowNative = fast || region.label == "reference_content"
            if allowNative, !hasFormula, kind != .table, kind != .formula, kind != .image,
               let text = selectedText(in: region.rect), Self.usable(text, area: rect.width * rect.height),
               fast || Self.isCompleteReference(text) {
                return Slice(kind: kind, crop: crop, text: text)
            }
            return Slice(kind: kind, crop: crop, text: nil)
        }
        let requests = slices.indices.filter { slices[$0].kind != .image && slices[$0].text == nil }
        var recognized = slices.map(\.text)
        let available = slices.count - requests.count
        if !requests.isEmpty { await progress(available + 1, slices.count) }
        try await PaperTranslator.process(requests, operation: { index in
            let slice = slices[index]
            return try await Self.recognize(slice.crop, kind: slice.kind, using: engine)
        }) { index, text, done in
            recognized[index] = text
            if done < requests.count { await progress(available + done + 1, slices.count) }
        }

        var blocks: [PaperBlock] = []
        for (offset, slice) in slices.enumerated() {
            try Task.checkCancellation()
            let kind = slice.kind
            let crop = slice.crop
            if kind == .image {
                let asset = try output.saveImage(Self.png(crop))
                blocks.append(PaperBlock(page: number, kind: .image, asset: asset))
                continue
            }
            guard let raw = recognized[offset] else { throw PaperFailure.failedPage }
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == .table {
                let asset = try output.saveImage(Self.png(crop))
                blocks.append(PaperBlock(page: number, kind: .table, text: cleaned, asset: asset))
            } else if cleaned.isEmpty || cleaned.contains("\u{fffd}") {
                let asset = try output.saveImage(Self.png(crop))
                blocks.append(PaperBlock(page: number, kind: .image, asset: asset))
            } else if kind == .formula {
                blocks.append(PaperBlock(page: number, kind: .formula, text: PaperText.formula(cleaned)))
            } else {
                for part in cleaned.components(separatedBy: "\n\n") {
                    let text = PaperText.reflow(part)
                    if !text.isEmpty { blocks.append(PaperBlock(page: number, kind: kind, text: text)) }
                }
            }
        }
        return blocks
    }

    func selectedText(in rect: CGRect) -> String? {
        let flipped = CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY, width: rect.width, height: rect.height)
        let points = flipped.applying(drawingTransform.inverted())
        return page.selection(for: points)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Private

    private struct Slice: Sendable {
        let kind: PaperBlock.Kind
        let crop: CGImage
        let text: String?
    }

    private let page: PDFPage
    private let drawingTransform: CGAffineTransform

    private static func kind(for label: String) -> PaperBlock.Kind {
        switch label {
        case "doc_title": .title
        case "paragraph_title": .heading
        case "figure_title", "footnote", "vision_footnote": .caption
        case "table": .table
        case "algorithm", "chart", "image", "seal": .image
        case "display_formula", "formula", "inline_formula": .formula
        case "formula_number": .equationNumber
        case "reference", "reference_content": .reference
        default: .body
        }
    }

    private static func splitRows(_ crop: CGImage) -> (CGImage, CGImage)? {
        let width = min(crop.width, 240)
        let height = crop.height
        guard height > 120, let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        bitmap.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        for distance in 0 ... height / 5 {
            for row in [height / 2 + distance, height / 2 - distance] {
                let start = row * width
                if (start ..< start + width).contains(where: { pixels[$0] < 238 }) { continue }
                let top = CGRect(x: 0, y: 0, width: crop.width, height: row)
                let bottom = CGRect(x: 0, y: row, width: crop.width, height: height - row)
                guard let first = crop.cropping(to: top), let second = crop.cropping(to: bottom) else { return nil }
                return (first, second)
            }
        }
        return nil
    }

    private static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private static func scaled(_ crop: CGImage, budget: Int) throws -> CGImage {
        let ratio = sqrt(Double(budget) / Double(crop.width * crop.height))
        guard ratio < 1 else { return crop }
        let width = max(1, Int(Double(crop.width) * ratio))
        let height = max(1, Int(Double(crop.height) * ratio))
        guard let context = canvas(width, height) else { throw PaperFailure.failedPage }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw PaperFailure.failedPage }
        return image
    }

    /// A large paragraph is split on blank rows. If the model still reaches its
    /// context limit, preserve the source crop instead of saving a partial result.
    private static func recognize(
        _ crop: CGImage,
        kind: PaperBlock.Kind,
        using engine: PaperTranslator
    ) async throws
        -> String {
        try Task.checkCancellation()
        let prose = kind != .table && kind != .formula
        let pixels = crop.width * crop.height
        let budget = 1_300_000
        let prompt = kind == .formula ? "Formula Recognition:" : (kind == .table ? "Table Recognition:" : "OCR:")
        let split = prose && pixels > budget ? Self.splitRows(crop) : nil
        if split == nil {
            let scaled = try Self.scaled(crop, budget: budget)
            do {
                return try await engine.recognize(Self.png(scaled), prompt)
            } catch LocalInference.Failure.contextLengthExceeded {
                guard prose else { return "" }
            }
        }
        guard let (top, bottom) = split ?? Self.splitRows(crop) else { return "" }
        let first = try await recognize(top, kind: kind, using: engine)
        let second = try await recognize(bottom, kind: kind, using: engine)
        guard !first.isEmpty, !second.isEmpty else { return "" }
        return first + "\n" + second
    }
}
