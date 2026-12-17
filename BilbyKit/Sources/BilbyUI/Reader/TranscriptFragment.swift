import AppKit

final class TranscriptDrawing: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        TranscriptFragment(textElement: textElement, range: textElement.elementRange)
    }
}

final class TranscriptFragment: NSTextLayoutFragment {
    private static let ruleSpace: CGFloat = 10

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
        isMissingSound ? super.renderingSurfaceBounds.union(column) : super.renderingSurfaceBounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if isMissingSound { drawRules(at: point, in: context) }
        super.draw(at: point, in: context)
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
