import AppKit
import SwiftUI

struct ReaderView<Header: View, Player: View>: NSViewRepresentable {
    let header: Header
    let player: Player?
    let layout: TranscriptLayout?
    let play: ((TimeInterval) -> Void)?
    let follower: TranscriptFollower?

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
        follower?.reader = textView
        scrollView.scrolledByHand = { [weak textView, weak follower] in
            textView?.pointAt(nil)
            follower?.scrolledByHand()
        }
        update(scrollView, context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: ReaderScrollView, context: Context) {
        update(scrollView, context.coordinator)
    }

    private func update(_ scrollView: ReaderScrollView, _ coordinator: Coordinator) {
        let textView = coordinator.textView
        scrollView.show(player, below: follower.map(BackToPlayback.init))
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
        Task { [weak follower] in follower?.update() }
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

@MainActor
private struct Glide {
    let start: CGFloat
    let place: () -> CGFloat?
    let began: CFTimeInterval
    let link: CADisplayLink
}

final class ReaderScrollView: NSScrollView {
    private static let mostTries = 6
    weak var header: NSView?
    private static let glideTime: CFTimeInterval = 0.3

    var scrolledByHand: (() -> Void)?
    var glides: () -> Bool = { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var isSeen: () -> Bool = { false }
    private var player: PlayerHost?
    private var glide: Glide?
    private var top: CGFloat = 0
    private var isMoving = false

    init() {
        super.init(frame: .zero)
        isSeen = { [weak self] in self?.window?.occlusionState.contains(.visible) == true }
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipMoved), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    @objc private func clipMoved() {
        guard contentView.bounds.minY != top else { return }
        top = contentView.bounds.minY
        if !isMoving { scrolledByHand?() }
    }

    func move(to place: @escaping () -> CGFloat?) {
        stopGliding()
        guard let end = place() else { return }
        let start = contentView.bounds.minY
        let isNear = abs(end - start) < contentView.bounds.height
        guard isNear, glides(), isSeen() else { return settle(at: place) }
        let link = displayLink(target: self, selector: #selector(glideOn))
        glide = Glide(start: start, place: place, began: CACurrentMediaTime(), link: link)
        link.add(to: .main, forMode: .common)
    }

    @objc private func glideOn() {
        guard let glide else { return }
        let share = min(1, (CACurrentMediaTime() - glide.began) / Self.glideTime)
        guard share < 1, let end = glide.place() else {
            stopGliding()
            return settle(at: glide.place)
        }
        let eased = share * share * (3 - 2 * share)
        scroll(to: glide.start + (end - glide.start) * eased)
    }

    var isGliding: Bool { glide != nil }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { stopGliding() }
        super.viewWillMove(toWindow: window)
    }

    private func stopGliding() {
        glide?.link.invalidate()
        glide = nil
    }

    private func settle(at place: () -> CGFloat?) {
        for _ in 0..<Self.mostTries {
            guard let end = place() else { return }
            let before = contentView.bounds.minY
            scroll(to: end)
            documentView?.layoutSubtreeIfNeeded()
            if contentView.bounds.minY == before { return }
        }
    }

    private func scroll(to end: CGFloat) {
        isMoving = true
        defer { isMoving = false }
        let room = (documentView?.frame.height ?? 0) + contentInsets.bottom - contentView.bounds.height
        contentView.scroll(to: CGPoint(x: contentView.bounds.minX, y: max(0, min(end, room)).rounded()))
        reflectScrolledClipView(contentView)
    }

    override func scrollWheel(with event: NSEvent) {
        stopGliding()
        super.scrollWheel(with: event)
    }

    func show(_ bar: (some View)?, below above: (some View)?) {
        guard let bar else {
            player?.removeFromSuperview()
            player = nil
            contentInsets.bottom = 0
            scrollerInsets.bottom = 0
            return
        }
        let host = player ?? PlayerHost()
        host.show(bar, below: above)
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
    private let startHere = NSHostingView(rootView: AnyView(EmptyView()))
    private(set) var transcript: TranscriptLayout?
    private var pointedAt: Place?

    var timeline: Timeline? { transcript?.timeline }

    var mark: Mark? {
        get { drawing.mark }
        set {
            guard newValue != drawing.mark else { return }
            color(drawing.mark?.word, isSpoken: false)
            drawing.mark = newValue
            color(newValue?.word, isSpoken: true)
            redrawText()
            showStart()
        }
    }

    var play: ((TimeInterval) -> Void)? {
        didSet {
            guard (play == nil) != (oldValue == nil) else { return }
            linkTextAttributes = play == nil ? Self.silent : Self.playable
            redrawText()
            showStart()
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
        startHere.sizingOptions = []
        startHere.safeAreaRegions = []
        startHere.isHidden = true
        addSubview(startHere)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
        placeText()
    }

    func show(_ layout: TranscriptLayout?) {
        mark = nil
        pointAt(nil)
        transcript = layout
        textStorage?.setAttributedString(layout?.text ?? NSAttributedString())
        isSelectable = layout != nil
        if layout == nil, window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    private func redrawText() {
        for view in subviews where view !== header && view !== startHere {
            view.needsDisplay = true
            for paragraph in view.subviews { paragraph.needsDisplay = true }
        }
    }

    private func color(_ word: NSRange?, isSpoken: Bool) {
        guard let word = word.flatMap(textRange) else { return }
        if isSpoken {
            textLayoutManager?.addRenderingAttribute(
                .foregroundColor, value: NSColor(resource: .timeInk), for: word)
        } else {
            textLayoutManager?.removeRenderingAttribute(.foregroundColor, for: word)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointAt(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointAt(nil)
    }

    func pointAt(_ point: CGPoint?) {
        let place = point.flatMap { isShown($0) ? place(at: $0) : nil }
        guard place != pointedAt else { return }
        pointedAt = place
        showStart()
    }

    var offeredStart: TimeInterval? {
        guard play != nil, let place = pointedAt, place.canStartHere, let start = place.start,
            mark?.ranges.contains(where: { place.range.intersection($0) != nil }) != true
        else { return nil }
        return start
    }

    private func showStart() {
        guard let start = offeredStart, let place = pointedAt,
            let line = frame(of: NSRange(location: place.range.location, length: 1))
        else {
            startHere.isHidden = true
            return
        }
        startHere.rootView = AnyView(StartHere(start: start) { [weak self] in self?.play?(start) })
        startHere.frame = CGRect(
            x: ReaderSize.margin - ReaderSize.startHereGap - ReaderSize.startHere,
            y: (line.midY - ReaderSize.startHere / 2).rounded(), width: ReaderSize.startHere,
            height: ReaderSize.startHere)
        startHere.isHidden = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let time = linkedTime(at: point)
        let menu = time == nil ? super.menu(for: event) : NSMenu()
        guard play != nil, let start = time ?? place(at: point)?.start else { return time == nil ? menu : nil }
        let item = NSMenuItem(
            title: localized("Play from \(Wording.position(start))"), action: #selector(playFromMenu), keyEquivalent: ""
        )
        item.target = self
        item.representedObject = start
        if menu?.items.isEmpty == false { menu?.insertItem(.separator(), at: 0) }
        menu?.insertItem(item, at: 0)
        return menu
    }

    @objc private func playFromMenu(_ item: NSMenuItem) {
        (item.representedObject as? TimeInterval).map { play?($0) }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let play, let start = transcript?.place(at: selectedRange().location)?.start else { return nil }
        return [
            NSAccessibilityCustomAction(name: localized("Play from \(Wording.spokenLength(start))")) {
                play(start)
                return true
            }
        ]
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
        super.accessibilityChildren()?.filter { ($0 as AnyObject) !== header && ($0 as AnyObject) !== startHere }
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        transcript?.turns.isEmpty != false
            ? [] : [NSAccessibilityCustomRotor(label: localized("Passages"), itemSearchDelegate: self)]
    }

    nonisolated func rotor(
        _ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        let current = searchParameters.currentItem?.targetRange
        let isNext = searchParameters.searchDirection == .next
        let filter = searchParameters.filterString
        let turn = MainActor.assumeIsolated {
            let candidates = (transcript?.turns ?? []).filter {
                filter.isEmpty || $0.label.localizedStandardContains(filter)
            }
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

private struct StartHere: View {
    let start: TimeInterval
    let play: () -> Void

    var body: some View {
        let label = localized("Play from \(Wording.position(start))")
        Button(action: play) {
            Image(systemName: "play.fill")
                .icon(IconSize.chevron)
        }
        .buttonStyle(.bilbyIcon(width: ReaderSize.startHere, height: ReaderSize.startHere))
        .help(label)
        .accessibilityHidden(true)
    }
}
