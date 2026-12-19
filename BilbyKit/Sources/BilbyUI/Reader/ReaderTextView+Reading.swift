import AppKit
import SwiftUI

extension ReaderTextView {
    private static let edgeMargin: CGFloat = 8
    private static let topMargin: CGFloat = 12
    private static let comfort: CGFloat = 0.86
    private static let readingLine: CGFloat = 0.28

    var isBusy: Bool {
        guard selectedRange().length == 0, editing == nil else { return true }
        guard let window else { return false }
        return window.attachedSheet != nil || PlaybackKeys.showsAList(window)
            || window.childWindows?.contains { $0 is ReaderPanel } == true
    }

    private var shownHeight: CGFloat {
        guard let scrollView = enclosingScrollView else { return bounds.height }
        return max(0, scrollView.contentView.bounds.height - scrollView.contentInsets.bottom)
    }

    private var shownTop: CGFloat { enclosingScrollView?.contentView.bounds.minY ?? 0 }

    func isShown(_ point: CGPoint) -> Bool {
        point.y < shownTop + shownHeight
    }

    func showNow(_ range: NSRange) {
        guard let scrollView = enclosingScrollView as? ReaderScrollView, let frame = frame(of: range) else { return }
        let top = frame.minY - shownTop
        guard top <= Self.topMargin || frame.maxY - shownTop >= shownHeight * Self.comfort else { return }
        scrollView.jump { [weak self] in
            guard let self, let frame = self.frame(of: range) else { return nil }
            return frame.minY - shownHeight * Self.readingLine
        }
    }

    func makeRoom(beside range: NSRange, for height: CGFloat) {
        guard let scrollView = enclosingScrollView as? ReaderScrollView, let frame = frame(of: range) else { return }
        let needed = height + Self.topMargin
        let above = frame.minY - shownTop
        let below = shownHeight - (frame.maxY - shownTop)
        guard above < Self.topMargin || below < 0 || (above < needed && below < needed) else { return }
        scrollView.jump { [weak self] in
            guard let self, let frame = self.frame(of: range) else { return nil }
            return min(frame.maxY + needed - shownHeight, frame.minY - Self.topMargin)
        }
    }

    func bringIn(_ range: NSRange) {
        guard let scrollView = enclosingScrollView as? ReaderScrollView, let frame = frame(of: range) else { return }
        let top = frame.minY - shownTop
        guard top <= Self.topMargin || frame.maxY - shownTop >= shownHeight * Self.comfort else { return }
        scrollView.move { [weak self] in
            guard let self, let frame = self.frame(of: range) else { return nil }
            return frame.minY - shownHeight * Self.readingLine
        }
    }

    func edge(hiding range: NSRange) -> VerticalEdge? {
        if let shown = laidOutRange {
            if range.upperBound <= shown.location { return .top }
            if range.location >= shown.upperBound { return .bottom }
        }
        guard let frame = frame(of: range) else { return nil }
        if frame.maxY <= shownTop + Self.edgeMargin { return .top }
        return frame.minY >= shownTop + shownHeight - Self.edgeMargin ? .bottom : nil
    }

    private var laidOutRange: NSRange? {
        guard let manager = textLayoutManager, let content = manager.textContentManager,
            let shown = manager.textViewportLayoutController.viewportRange
        else { return nil }
        let start = content.offset(from: content.documentRange.location, to: shown.location)
        return NSRange(location: start, length: content.offset(from: shown.location, to: shown.endLocation))
    }

    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let content = textLayoutManager?.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    func frame(of range: NSRange) -> CGRect? {
        guard let manager = textLayoutManager, let place = textRange(range) else { return nil }
        manager.ensureLayout(for: place)
        var frame = CGRect.null
        manager.enumerateTextSegments(in: place, type: .standard, options: []) { _, part, _, _ in
            frame = frame.union(part)
            return true
        }
        return frame.isNull ? nil : frame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func place(at point: CGPoint) -> Place? {
        let inside = CGPoint(x: 1, y: point.y - textContainerOrigin.y)
        guard let manager = textLayoutManager, let content = manager.textContentManager,
            let fragment = manager.textLayoutFragment(for: inside),
            (fragment.layoutFragmentFrame.minY..<fragment.layoutFragmentFrame.maxY).contains(inside.y)
        else { return nil }
        return transcript?.place(
            at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
    }

    func linkedTime(at point: CGPoint) -> TimeInterval? {
        let index = characterIndexForInsertion(at: point)
        guard let textStorage else { return nil }
        for index in [index, index - 1] where textStorage.length > index && index >= 0 {
            var range = NSRange()
            guard let link = textStorage.attribute(.link, at: index, effectiveRange: &range),
                let time = TimeLink.time(of: link), frame(of: range)?.contains(point) == true
            else { continue }
            return time
        }
        return nil
    }
}
