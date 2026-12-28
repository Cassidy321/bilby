import AppKit
import SwiftUI

struct ReaderView<Header: View, Player: View>: NSViewRepresentable {
    let header: Header
    let player: Player?
    let layout: TranscriptLayout?
    let play: ((TimeInterval) -> Void)?
    let follower: TranscriptFollower?
    var namer: VoiceNamer?
    var canName = false
    var corrector: Corrector?
    var canCorrect = false
    var notice: AnyView?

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
        namer?.reader = textView
        corrector?.reader = textView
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
        scrollView.show(
            player,
            below: VStack(spacing: PlayerSize.aboveGap) {
                notice
                follower.map(BackToPlayback.init)
            })
        textView.play = play
        textView.namer = canName ? namer : nil
        textView.corrector = canCorrect ? corrector : nil
        textView.engineTexts = corrector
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

    func jump(to place: @escaping () -> CGFloat?) {
        stopGliding()
        settle(at: place)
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
    let drawing = TranscriptDrawing()
    private let startHere = NSHostingView(rootView: AnyView(EmptyView()))
    let correctionBar = NSHostingView(rootView: AnyView(EmptyView()))
    let typing = UndoManager()
    private(set) var transcript: TranscriptLayout?
    private var pointedAt: Place?
    private var laterWrap: Task<Void, Never>?
    private var isWrapping = false
    private var wrapTime: TimeInterval = 0
    var editing: Editing?

    weak var corrector: Corrector? {
        didSet {
            if corrector == nil, oldValue != nil, editing != nil { oldValue?.close() }
        }
    }

    weak var engineTexts: Corrector?
    private var inkedMark: NSRange?

    weak var namer: VoiceNamer? {
        didSet {
            guard (namer == nil) != (oldValue == nil) else { return }
            showHints()
        }
    }

    var namedHead: Head? {
        didSet {
            guard namedHead != oldValue else { return }
            relight()
            showHints()
        }
    }

    var engineTextPlace: Int? {
        didSet {
            guard engineTextPlace != oldValue else { return }
            relight()
        }
    }

    var timeline: Timeline? { transcript?.timeline }

    var mark: Mark? {
        get { drawing.mark }
        set {
            guard newValue != drawing.mark, editing == nil || newValue == nil else { return }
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
        max(0, frame.width - ReaderSize.margin * 2)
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
        selectedTextAttributes = [
            .backgroundColor: NSColor.selectedTextBackgroundColor, .foregroundColor: NSColor(resource: .text),
        ]
        textLayoutManager?.delegate = drawing
        setAccessibilityLabel(localized("Transcript"))
        header.sizingOptions = []
        header.safeAreaRegions = []
        addSubview(header)
        startHere.sizingOptions = []
        startHere.safeAreaRegions = []
        startHere.isHidden = true
        addSubview(startHere)
        correctionBar.sizingOptions = [.intrinsicContentSize]
        correctionBar.safeAreaRegions = []
        correctionBar.isHidden = true
        addSubview(correctionBar)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
        placeText()
    }

    func show(_ layout: TranscriptLayout?) {
        if let layout, layout.version == transcript?.version { return }
        engineTexts?.closeEngineText()
        if editing != nil { corrector?.close() }
        if let layout, layout.version == transcript?.version { return }
        ink(nil)
        drawing.lit = nil
        if let layout, let renames = layout.renames, renames.from == transcript?.version {
            return rename(to: layout, renames.changes)
        }
        if let layout, let shown = transcript, let changes = layout.changes(from: shown) {
            return patch(to: layout, changes)
        }
        mark = nil
        pointAt(nil)
        namedHead = nil
        transcript = layout
        textStorage?.setAttributedString(layout?.text ?? NSAttributedString())
        isSelectable = layout != nil
        showHints()
        if layout == nil, window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    private func rename(to layout: TranscriptLayout, _ changes: [Rename]) {
        let shift = Shift(changes)
        let kept = mark.map { Mark(ranges: $0.ranges.map { shift($0) }, word: $0.word.map { shift($0) }) }
        mark = nil
        pointAt(nil)
        drawing.lit = nil
        if let storage = textStorage {
            storage.beginEditing()
            for change in changes.reversed() { storage.replaceCharacters(in: change.range, with: change.name) }
            storage.endEditing()
        }
        transcript = layout
        namedHead = namedHead.flatMap { head in layout.heads.first { $0.line.location == shift(head.line.location) } }
        relight()
        mark = kept
        showHints()
    }

    private func patch(to layout: TranscriptLayout, _ changes: [Patch]) {
        let shift = Shift(changes)
        let kept = mark.map { Mark(ranges: $0.ranges.map { shift($0) }, word: $0.word.map { shift($0) }) }
        mark = nil
        pointAt(nil)
        let selection = selectedRange()
        if let storage = textStorage {
            storage.beginEditing()
            for change in changes.reversed() { storage.replaceCharacters(in: change.range, with: change.text) }
            storage.endEditing()
        }
        transcript = layout
        namedHead = namedHead.flatMap { head in layout.heads.first { $0.line.location == shift(head.line.location) } }
        relight()
        setSelectedRange(NSRange(location: min(shift(selection.location), textStorage?.length ?? 0), length: 0))
        mark = kept.flatMap { kept in
            let length = textStorage?.length ?? 0
            return kept.ranges.allSatisfy { $0.upperBound <= length } ? kept : nil
        }
        showHints()
    }

    private func showHints() {
        let open = namedHead.flatMap { head in transcript?.names.root(of: head.voice) }
        let hinted =
            namer == nil
            ? []
            : Set(
                (transcript?.hintedHeads ?? []).filter { transcript?.names.root(of: $0.voice) != open }.map(
                    \.line.location))
        guard hinted != drawing.hinted else { return }
        drawing.hinted = hinted
        redrawText()
    }

    private func relight(hovered: NSRange? = nil) {
        let open = namedHead?.name ?? engineTextPlace.flatMap { transcript?.places[safe: $0]?.mark }
        let range = open ?? hovered
        let isOpen = open != nil
        guard range != drawing.lit || isOpen != drawing.isLitOpen else { return }
        drawing.lit = range
        drawing.isLitOpen = isOpen
        ink(range.flatMap { range in transcript?.head(at: range.location)?.name == range ? nil : range })
        redrawText()
    }

    private func ink(_ mark: NSRange?) {
        guard mark != inkedMark else { return }
        let length = textStorage?.length ?? 0
        if let old = inkedMark, old.upperBound <= length, let range = textRange(old) {
            textLayoutManager?.removeRenderingAttribute(.foregroundColor, for: range)
        }
        inkedMark = mark
        if let mark, mark.upperBound <= length, let range = textRange(mark) {
            textLayoutManager?.addRenderingAttribute(.foregroundColor, value: NSColor(resource: .text), for: range)
        }
    }

    func nameFrame(of head: Head) -> CGRect? {
        frame(of: head.name)
    }

    private func hintFrame(of head: Head) -> CGRect? {
        guard drawing.hinted.contains(head.line.location), let line = frame(of: head.line) else { return nil }
        let size = TranscriptFragment.hint.size()
        return CGRect(
            x: line.maxX + TranscriptFragment.hintGap, y: line.midY - size.height / 2, width: size.width,
            height: size.height)
    }

    func head(at point: CGPoint) -> Head? {
        guard namer != nil, let place = place(at: point), let head = transcript?.head(of: place),
            head.line.location == place.range.location
        else { return nil }
        let frames = [nameFrame(of: head), hintFrame(of: head)].compactMap { $0 }
        return frames.contains { $0.insetBy(dx: -3, dy: -2).contains(point) } ? head : nil
    }

    func head(of place: Place) -> Head? {
        transcript?.head(of: place)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if editing != nil {
            if isInEditedText(point) { return super.mouseDown(with: event) }
            corrector?.finish(keeping: true)
        }
        if event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]) {
            if let head = head(at: point), let namer { return namer.open(head) }
            if let place = putBack(at: point), let corrector { return corrector.restore(place) }
            if let mark = correctedMark(at: point), let engineTexts {
                return engineTexts.showEngineText(at: mark.place)
            }
        }
        if event.clickCount == 2, event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]),
            let corrector, let (place, word) = correctable(at: point)
        {
            super.mouseDown(with: event)
            if selectedRange() == word { corrector.begin(at: place, selecting: word) }
            return
        }
        super.mouseDown(with: event)
    }

    func redrawText() {
        for view in subviews where view !== header && view !== startHere && view !== correctionBar {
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
        guard editing == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        pointAt(point)
        let hovered = isShown(point) ? head(at: point)?.name ?? correctedMark(at: point)?.range : nil
        if hovered != nil { NSCursor.pointingHand.set() }
        relight(hovered: hovered)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointAt(nil)
        relight()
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
        if editing != nil {
            if isInEditedText(point) { return super.menu(for: event) }
            corrector?.finish(keeping: true)
        }
        let time = linkedTime(at: point)
        let menu = time == nil ? super.menu(for: event) : NSMenu()
        var items: [NSMenuItem] = []
        func add(_ title: String, _ action: Selector, _ value: Any) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            items.append(item)
        }
        if play != nil, let start = time ?? place(at: point)?.start {
            add(localized("Play from \(Wording.position(start))"), #selector(playFromMenu), start)
        }
        if time == nil, let index = placeIndex(at: point), transcript?.places[index].isRemoved == false {
            if corrector != nil { add(localized("Correct"), #selector(correctFromMenu), index) }
            add(localized("Copy Passage"), #selector(copyPassage), index)
        }
        if time == nil, let head = place(at: point).flatMap(head(of:)), let title = namingTitle(of: head) {
            if !items.isEmpty { items.append(.separator()) }
            add("\(title)…", #selector(nameFromMenu), head.line.location)
        }
        guard !items.isEmpty else { return time == nil ? menu : nil }
        if menu?.items.isEmpty == false { items.append(.separator()) }
        for (index, item) in items.enumerated() { menu?.insertItem(item, at: index) }
        return menu
    }

    @objc private func correctFromMenu(_ item: NSMenuItem) {
        (item.representedObject as? Int).map { corrector?.begin(at: $0) }
    }

    @objc private func copyPassage(_ item: NSMenuItem) {
        guard let index = item.representedObject as? Int, let layout = transcript,
            layout.passages.indices.contains(index)
        else { return }
        var passage = layout.passages[index]
        passage.continues = false
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Passage.plainText(of: [passage], names: layout.names), forType: .string)
    }

    @objc private func playFromMenu(_ item: NSMenuItem) {
        (item.representedObject as? TimeInterval).map { play?($0) }
    }

    @objc private func nameFromMenu(_ item: NSMenuItem) {
        guard let location = item.representedObject as? Int,
            let head = transcript?.heads.first(where: { $0.line.location == location })
        else { return }
        namer?.open(head)
    }

    func namingTitle(of head: Head) -> String? {
        guard namer != nil, let names = transcript?.names else { return nil }
        let name = names.name(of: head.voice)
        return names.isNamed(head.voice) ? localized("Rename \(name)") : localized("Name \(name)")
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let place = transcript?.place(at: selectedRange().location) else { return nil }
        var actions: [NSAccessibilityCustomAction] = []
        if let play, let start = place.start {
            actions.append(
                NSAccessibilityCustomAction(name: localized("Play from \(Wording.spokenLength(start))")) {
                    play(start)
                    return true
                })
        }
        if let head = head(of: place), let title = namingTitle(of: head) {
            actions.append(
                NSAccessibilityCustomAction(name: title) { [weak self] in
                    self?.namer?.open(head)
                    return true
                })
        }
        if !place.isRemoved, let head = head(of: place), namer != nil {
            actions.append(
                NSAccessibilityCustomAction(name: localized("Change the Voice of This Passage")) { [weak self] in
                    self?.namer?.open(head, moving: true)
                    return true
                })
        }
        if let corrector, let index = transcript?.placeIndex(at: selectedRange().location) {
            let isRemoved = transcript?.places[index].isRemoved == true
            actions.append(
                NSAccessibilityCustomAction(name: isRemoved ? localized("Put Back") : localized("Correct")) {
                    isRemoved ? corrector.restore(index) : corrector.begin(at: index)
                    return true
                })
        }
        if let engineTexts, let index = transcript?.placeIndex(at: selectedRange().location),
            transcript?.places[index].isCorrected == true
        {
            actions.append(
                NSAccessibilityCustomAction(name: localized("See the Engine’s Text")) {
                    engineTexts.showEngineText(at: index)
                    return true
                })
        }
        return actions.isEmpty ? nil : actions
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil, editing != nil { corrector?.finish(keeping: true) }
        super.viewWillMove(toWindow: window)
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        TimeLink.time(of: link).map { play?($0) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHeader()
        placeBar()
        laterWrap?.cancel()
        guard textContainer?.size.width != columnWidth else { return }
        guard inLiveResize, TextWrap.waits(after: wrapTime) else { return wrapText() }
        laterWrap = Task { [weak self] in
            try? await Task.sleep(for: .seconds(TextWrap.pause))
            if !Task.isCancelled { self?.wrapText() }
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        laterWrap?.cancel()
        wrapText()
    }

    private func wrapText() {
        guard let textContainer, textContainer.size.width != columnWidth else { return }
        isWrapping = true
        textContainer.size = NSSize(width: columnWidth, height: CGFloat.greatestFiniteMagnitude)
    }

    override func layout() {
        let start = CACurrentMediaTime()
        let heightBeforeText = frame.height
        super.layout()
        if frame.height != heightBeforeText { super.layout() }
        if isWrapping { wrapTime = CACurrentMediaTime() - start }
        isWrapping = false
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
            width: ReaderSize.margin, height: (headerHeight + ReaderSize.textGap + ReaderSize.bottom) / 2)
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
            let names = transcript?.names ?? VoiceNames()
            let candidates = (transcript?.turns ?? []).filter {
                filter.isEmpty || $0.label(names).localizedStandardContains(filter)
            }
            guard let current else { return isNext ? candidates.first : candidates.last }
            return isNext
                ? candidates.first { $0.range.location > current.location }
                : candidates.last { $0.range.location < current.location }
        }
        guard let turn else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = turn.range
        result.customLabel = MainActor.assumeIsolated { turn.label(transcript?.names ?? VoiceNames()) }
        return result
    }
}

private struct StartHere: View {
    let start: TimeInterval
    let play: () -> Void

    var body: some View {
        let label = localized("Play from \(Wording.position(start))")
        Button(action: play) {
            Icon(.play, side: IconSize.small)
        }
        .buttonStyle(.bilbyIcon(width: ReaderSize.startHere, height: ReaderSize.startHere))
        .help(label)
        .accessibilityHidden(true)
    }
}
