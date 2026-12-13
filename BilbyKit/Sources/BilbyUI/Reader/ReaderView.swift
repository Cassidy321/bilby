import AppKit
import SwiftUI

struct ReaderView<Header: View>: NSViewRepresentable {
    let header: Header
    let layout: TranscriptLayout?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = ReaderScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        let textView = context.coordinator.textView
        textView.frame = CGRect(origin: .zero, size: scrollView.contentSize)
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        scrollView.header = textView.header
        textView.header.setAccessibilityParent(scrollView)
        update(context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        update(context.coordinator)
    }

    private func update(_ coordinator: Coordinator) {
        let textView = coordinator.textView
        textView.header.rootView = AnyView(
            header
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { [weak textView] height in
                    textView?.headerHeight = height
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        guard coordinator.shown !== layout?.text || coordinator.isEmpty != (layout == nil) else { return }
        coordinator.shown = layout?.text
        coordinator.isEmpty = layout == nil
        textView.show(layout)
    }

    @MainActor
    final class Coordinator {
        let textView = ReaderTextView(usingTextLayoutManager: true)
        var shown: NSAttributedString?
        var isEmpty: Bool?

        init() {
            textView.configure()
        }
    }
}

final class ReaderScrollView: NSScrollView {
    weak var header: NSView?

    override func accessibilityChildren() -> [Any]? {
        guard let header else { return super.accessibilityChildren() }
        return [header] + (super.accessibilityChildren() ?? [])
    }
}

final class ReaderTextView: NSTextView, NSAccessibilityCustomRotorItemSearchDelegate {
    let header = NSHostingView(rootView: AnyView(EmptyView()))
    private var turns: [Turn] = []

    var headerHeight: CGFloat = 0 {
        didSet {
            guard headerHeight != oldValue else { return }
            placeText()
        }
    }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: ReaderSize.margin, y: headerHeight + ReaderSize.textGap)
    }

    private var columnWidth: CGFloat {
        max(0, min(TranscriptLayout.columnWidth, frame.width - ReaderSize.margin * 2))
    }

    func configure() {
        isEditable = false
        isSelectable = false
        isRichText = false
        importsGraphics = false
        allowsUndo = false
        drawsBackground = false
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        setAccessibilityLabel(localized("Transcript"))
        header.sizingOptions = []
        header.safeAreaRegions = []
        addSubview(header)
        placeText()
    }

    func show(_ layout: TranscriptLayout?) {
        turns = layout?.turns ?? []
        textStorage?.setAttributedString(layout?.text ?? NSAttributedString())
        isSelectable = layout != nil
        if layout == nil, window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    override func mouseDown(with event: NSEvent) {
        guard !header.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        super.mouseDown(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHeader()
        let width = columnWidth
        if let container = textContainer, container.size.width != width {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    private func placeHeader() {
        header.frame = CGRect(x: ReaderSize.margin, y: 0, width: columnWidth, height: headerHeight)
    }

    private func placeText() {
        placeHeader()
        textContainerInset = NSSize(
            width: ReaderSize.margin, height: (headerHeight + ReaderSize.textGap + ReaderSize.margin) / 2)
        invalidateTextContainerOrigin()
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        needsDisplay = true
    }

    override func accessibilityChildren() -> [Any]? {
        super.accessibilityChildren()?.filter { ($0 as AnyObject) !== header }
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        turns.isEmpty ? [] : [NSAccessibilityCustomRotor(label: localized("Passages"), itemSearchDelegate: self)]
    }

    nonisolated func rotor(
        _ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        let current = searchParameters.currentItem?.targetRange
        let isNext = searchParameters.searchDirection == .next
        let filter = searchParameters.filterString
        let turn = MainActor.assumeIsolated {
            let candidates = turns.filter { filter.isEmpty || $0.label.localizedStandardContains(filter) }
            guard let current else { return isNext ? candidates.first : candidates.last }
            return isNext
                ? candidates.first { $0.range.location > current.location }
                : candidates.last { $0.range.location < current.location }
        }
        guard let turn else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = turn.range
        result.customLabel = turn.label
        return result
    }
}
