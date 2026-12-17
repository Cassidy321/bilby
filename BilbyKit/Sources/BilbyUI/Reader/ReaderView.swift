import AppKit
import SwiftUI

struct ReaderView<Header: View, Player: View>: NSViewRepresentable {
    let header: Header
    let player: Player?
    let layout: TranscriptLayout?
    let play: ((TimeInterval) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ReaderScrollView {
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
        update(scrollView, context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: ReaderScrollView, context: Context) {
        update(scrollView, context.coordinator)
    }

    private func update(_ scrollView: ReaderScrollView, _ coordinator: Coordinator) {
        let textView = coordinator.textView
        scrollView.show(player)
        textView.play = play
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
    private var player: PlayerHost?

    func show(_ bar: (some View)?) {
        guard let bar else {
            player?.removeFromSuperview()
            player = nil
            contentInsets.bottom = 0
            scrollerInsets.bottom = 0
            return
        }
        let host = player ?? PlayerHost()
        host.show(bar)
        guard player == nil else { return }
        player = host
        contentInsets.bottom = PlayerSize.room
        scrollerInsets.bottom = -PlayerSize.room
        addSubview(host, positioned: .below, relativeTo: verticalScroller)
        host.setAccessibilityParent(self)
        tile()
    }

    override func tile() {
        super.tile()
        guard let player else { return }
        let text = contentView.frame
        player.frame = CGRect(
            x: text.minX, y: text.maxY - PlayerSize.host, width: text.width,
            height: PlayerSize.host)
    }

    override func accessibilityChildren() -> [Any]? {
        let text = super.accessibilityChildren()?.filter { ($0 as AnyObject) !== player } ?? []
        return [header].compactMap { $0 } + text + [player].compactMap { $0 }
    }
}

final class ReaderTextView: NSTextView, NSAccessibilityCustomRotorItemSearchDelegate {
    private static let playable: [NSAttributedString.Key: Any] = [
        .foregroundColor: NSColor(resource: .timeInk), .underlineStyle: NSUnderlineStyle.single.rawValue,
        .underlineColor: NSColor(resource: .text3), .cursor: NSCursor.pointingHand,
    ]
    private static let silent: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor(resource: .text2)]

    let header = NSHostingView(rootView: AnyView(EmptyView()))
    private let drawing = TranscriptDrawing()
    private var turns: [Turn] = []

    var play: ((TimeInterval) -> Void)? {
        didSet {
            guard (play == nil) != (oldValue == nil) else { return }
            linkTextAttributes = play == nil ? Self.silent : Self.playable
            setNeedsDisplay(visibleRect)
        }
    }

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
        linkTextAttributes = Self.silent
        textLayoutManager?.delegate = drawing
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

    override func clicked(onLink link: Any, at charIndex: Int) {
        TimeLink.time(of: link).map { play?($0) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHeader()
        let width = columnWidth
        if let container = textContainer, container.size.width != width {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    override func layout() {
        let heightBeforeText = frame.height
        super.layout()
        if frame.height != heightBeforeText { super.layout() }
    }

    override func scrollPageDown(_ sender: Any?) {
        turnPage(1)
    }

    override func scrollPageUp(_ sender: Any?) {
        turnPage(-1)
    }

    private func turnPage(_ direction: CGFloat) {
        guard let scrollView = enclosingScrollView else { return }
        let shown = scrollView.contentView.bounds
        let page = max(0, shown.height - scrollView.contentInsets.bottom - ReaderSize.keptOnPage)
        scroll(CGPoint(x: shown.minX, y: shown.minY + direction * page))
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
