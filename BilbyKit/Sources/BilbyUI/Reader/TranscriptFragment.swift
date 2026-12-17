import AppKit

final class TranscriptDrawing: NSObject, NSTextLayoutManagerDelegate {
    var mark: Mark?

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = TranscriptFragment(textElement: textElement, range: textElement.elementRange)
        fragment.drawing = self
        return fragment
    }
}

final class TranscriptFragment: NSTextLayoutFragment {
    private static let ruleSpace: CGFloat = 10
    private static let markRadius: CGFloat = 4
    private static let markPadding = CGSize(width: 3, height: 2)
    private static let wordLine: CGFloat = 3

    weak var drawing: TranscriptDrawing?

    private var isMissingSound: Bool {
        guard let paragraph = (textElement as? NSTextParagraph)?.attributedString, paragraph.length > 0 else {
            return false
        }
        return paragraph.attribute(.missingSound, at: 0, effectiveRange: nil) != nil
    }

    private var column: CGRect {
        let frame = layoutFragmentFrame
        return CGRect(
            x: -frame.minX, y: 0, width: textLayoutManager?.textContainer?.size.width ?? frame.width,
            height: frame.height)
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(
            column.insetBy(dx: -Self.markPadding.width, dy: -Self.markPadding.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if isMissingSound { drawRules(at: point, in: context) }
        if let mark = drawing?.mark { draw(mark, at: point, in: context) }
        super.draw(at: point, in: context)
    }

    private func draw(_ mark: Mark, at point: CGPoint, in context: CGContext) {
        context.setFillColor(NSColor(resource: .bgCurrent).cgColor)
        for box in mark.ranges.flatMap(boxes) {
            let box = box.insetBy(dx: -Self.markPadding.width, dy: -Self.markPadding.height)
                .offsetBy(dx: point.x, dy: point.y)
            context.addPath(
                CGPath(
                    roundedRect: box, cornerWidth: Self.markRadius, cornerHeight: Self.markRadius, transform: nil))
            context.fillPath()
        }
        context.setFillColor(NSColor(resource: .playingMark).cgColor)
        for box in mark.word.map(boxes) ?? [] {
            context.fill(
                CGRect(
                    x: point.x + box.minX, y: point.y + box.maxY - Self.wordLine, width: box.width,
                    height: Self.wordLine))
        }
    }

    private func boxes(of range: NSRange) -> [CGRect] {
        guard let content = textLayoutManager?.textContentManager else { return [] }
        let start = content.offset(from: content.documentRange.location, to: rangeInElement.location)
        return textLineFragments.compactMap { line in
            let text = line.attributedString.string as NSString
            let shown = line.characterRange
            let asked = NSRange(location: range.location - start, length: range.length)
            guard var part = shown.intersection(asked) else { return nil }
            while part.length > 0, let last = Unicode.Scalar(text.character(at: part.upperBound - 1)),
                CharacterSet.whitespacesAndNewlines.contains(last)
            {
                part.length -= 1
            }
            guard part.length > 0,
                let font = line.attributedString.attribute(.font, at: part.location, effectiveRange: nil) as? NSFont
            else { return nil }
            let bounds = line.typographicBounds
            let left = line.locationForCharacter(at: part.location).x
            let right = line.locationForCharacter(at: part.upperBound).x
            return CGRect(
                x: bounds.minX + left, y: bounds.minY + line.glyphOrigin.y - font.ascender, width: right - left,
                height: font.ascender - font.descender)
        }
    }

    private func drawRules(at point: CGPoint, in context: CGContext) {
        guard textLineFragments.count == 1, let line = textLineFragments.first?.typographicBounds else { return }
        let column = column
        let y = line.midY.rounded()
        context.setFillColor(NSColor(resource: .controlBorder).cgColor)
        for (start, end) in [
            (column.minX, line.minX - Self.ruleSpace), (line.maxX + Self.ruleSpace, column.maxX),
        ] where end > start {
            context.fill(CGRect(x: point.x + start, y: point.y + y, width: end - start, height: 1))
        }
    }
}
