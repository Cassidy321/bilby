import AppKit
import BilbyCore
import Observation
import SwiftUI

@MainActor
@Observable
final class NamingDraft {
    let voice: Voice
    let given: String?
    let placeholder: String
    let passages: Int
    let sample: ClosedRange<TimeInterval>?
    var typed: String
    var highlighted: Int?

    init(voice: Voice, names: VoiceNames, passages: Int, sample: ClosedRange<TimeInterval>?) {
        self.voice = voice
        given = names.isNamed(voice) ? names.name(of: voice) : nil
        placeholder = names.root(of: voice).name
        self.passages = passages
        self.sample = sample
        typed = given ?? ""
    }

    var hasChanged: Bool {
        Edits.cleaned(typed) != given
    }

    nonisolated static var nameVerb: String {
        String(localized: "Name (verb)", defaultValue: "Name", bundle: .module)
    }

    var verb: String {
        given == nil ? Self.nameVerb : localized("Rename")
    }
}

@MainActor
final class VoiceNamer {
    weak var reader: ReaderTextView?
    let meetings: MeetingsModel
    let playback: PlaybackModel
    let meeting: UUID
    private var session: NamingSession?

    init(meetings: MeetingsModel, playback: PlaybackModel, meeting: UUID) {
        self.meetings = meetings
        self.playback = playback
        self.meeting = meeting
    }

    var isOpen: Bool { session != nil }

    func close() {
        session?.end(keeping: true)
    }

    func open(_ head: Head) {
        session?.end(keeping: true)
        meetings.finishTyping()
        guard meetings.canName(meeting), let reader, let text = meetings.text(of: meeting),
            let index = reader.transcript?.heads.firstIndex(of: head)
        else { return }
        reader.showNow(head.line)
        reader.layoutSubtreeIfNeeded()
        guard let window = reader.window, let frame = reader.nameFrame(of: head) else { return }
        let draft = NamingDraft(
            voice: head.voice, names: text.names, passages: text.layout.turnCount(of: head.voice),
            sample: text.longestPassage(of: head.voice))
        let anchor = window.convertToScreen(reader.convert(frame, to: nil)).offsetBy(
            dx: -ReaderSize.namePanelShift, dy: 0)
        let session = NamingSession(
            namer: self, draft: draft, head: index, anchor: anchor, floor: floor(of: reader, in: window),
            parent: window)
        session.title = reader.namingTitle(of: head) ?? draft.placeholder
        self.session = session
        reader.namedHead = head
        meetings.endTyping = { [weak session] in session?.end(keeping: true) }
        meetings.isNamingVoice = true
        session.begin()
    }

    private func floor(of reader: ReaderTextView, in window: NSWindow) -> CGFloat {
        guard let scroll = reader.enclosingScrollView else { return 0 }
        let clip = scroll.contentView
        let bottom = clip.convert(
            CGPoint(x: clip.bounds.minX, y: clip.bounds.maxY - scroll.contentInsets.bottom), to: nil)
        return window.convertToScreen(CGRect(origin: bottom, size: .zero)).minY
    }

    func openAtPlayback() {
        guard let text = meetings.text(of: meeting), let reader, let layout = reader.transcript else { return }
        let time = playback.meeting?.id == meeting ? playback.currentPosition : 0
        let spoken = text.passages.indices.last { (text.passages[$0].start ?? .infinity) <= time + 0.05 }
        let head =
            spoken.flatMap { layout.places.indices.contains($0) ? layout.head(of: layout.places[$0]) : nil }
            ?? layout.heads.first
        if let head { open(head) }
    }

    fileprivate func suggestions(for draft: NamingDraft) -> [SuggestedName] {
        meetings.suggestedNames(for: draft.voice, of: meeting, typed: draft.typed)
    }

    fileprivate var canSample: Bool {
        playback.meeting?.id == meeting && playback.canPlay
    }

    fileprivate func announce(_ suggestion: SuggestedName) {
        meetings.announce(
            suggestion.isHere ? localized("\(suggestion.name), in this meeting") : suggestion.name, .medium)
    }

    func twin(for draft: NamingDraft) -> Voice? {
        guard draft.hasChanged else { return nil }
        return meetings.twin(of: draft.voice, in: meeting, typed: draft.typed)
    }

    func finishes(_ draft: NamingDraft, among suggestions: [SuggestedName]) -> Bool {
        guard let index = draft.highlighted, suggestions.indices.contains(index) else { return true }
        draft.typed = suggestions[index].name
        draft.highlighted = nil
        return twin(for: draft) == nil
    }

    fileprivate func joined(to draft: NamingDraft) -> [Voice] {
        meetings.joined(to: draft.voice, in: meeting)
    }

    fileprivate func ownName(of voice: Voice) -> String {
        meetings.ownName(of: voice, in: meeting)
    }

    fileprivate func consequence(of draft: NamingDraft, twin: Voice) -> String {
        let name = meetings.text(of: meeting)?.names.name(of: twin) ?? twin.name
        return draft.passages == 1
            ? localized("\(name) is already in this meeting. 1 passage will move to that name.")
            : localized("\(name) is already in this meeting. \(draft.passages) passages will move to that name.")
    }

    fileprivate func separate(_ voice: Voice) {
        session?.end(keeping: false, byKeyboard: true)
        meetings.separate(voice, of: meeting)
    }

    fileprivate func toggleSample(of draft: NamingDraft) {
        if playback.sample != nil {
            playback.endSample()
        } else if let span = draft.sample {
            playback.playSample(span)
        }
    }

    fileprivate func ended(_ draft: NamingDraft, head index: Int, keeping: Bool, byKeyboard: Bool) {
        session = nil
        meetings.endTyping = nil
        meetings.isNamingVoice = false
        if playback.sample != nil { playback.endSample() }
        if keeping, draft.hasChanged {
            if let twin = meetings.twin(of: draft.voice, in: meeting, typed: draft.typed) {
                meetings.merge(draft.voice, into: twin, of: meeting)
            } else {
                meetings.name(draft.voice, of: meeting, as: draft.typed)
            }
        }
        guard let reader else { return }
        reader.namedHead = nil
        guard byKeyboard, let head = reader.transcript?.heads[safe: index] else { return }
        reader.window?.makeFirstResponder(reader)
        reader.setSelectedRange(NSRange(location: head.name.location, length: 0))
    }
}

@MainActor
final class NamingSession {
    private let panel: VoiceNamePanel
    private let draft: NamingDraft
    private let head: Int
    private let anchor: CGRect
    private let floor: CGFloat
    private weak var namer: VoiceNamer?
    private weak var parent: NSWindow?
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []
    private var isEnded = false

    var title: String {
        get { panel.title }
        set { panel.title = newValue }
    }

    init(namer: VoiceNamer, draft: NamingDraft, head: Int, anchor: CGRect, floor: CGFloat, parent: NSWindow) {
        self.namer = namer
        self.draft = draft
        self.head = head
        self.anchor = anchor
        self.floor = floor
        self.parent = parent
        panel = VoiceNamePanel()
        panel.setContent(
            VoiceNameView(namer: namer, draft: draft) { [weak self] keeping in
                self?.end(keeping: keeping, byKeyboard: true)
            } resized: { [weak self] height in
                self?.fit(height)
            })
    }

    func begin() {
        guard let parent, let frame = place(panel.fittingHeight) else { return end(keeping: false) }
        panel.appearance = parent.effectiveAppearance
        panel.show(at: frame)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        listen()
    }

    private func place(_ height: CGFloat) -> CGRect? {
        guard let screen = parent?.screen ?? NSScreen.main else { return nil }
        var room = screen.visibleFrame
        let raised = min(max(room.minY, floor), anchor.minY)
        room.size.height -= raised - room.minY
        room.origin.y = raised
        return MenuPlacement.voiceName.frame(
            anchor: anchor, contentHeight: height, contentWidth: ReaderSize.namePanel, screen: room)
    }

    func end(keeping: Bool, byKeyboard: Bool = false) {
        guard !isEnded else { return }
        isEnded = true
        monitor.map(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
        let hadKeyboard = panel.isKeyWindow
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if hadKeyboard { parent?.makeKey() }
        namer?.ended(draft, head: head, keeping: keeping, byKeyboard: byKeyboard)
    }

    private func fit(_ height: CGFloat) {
        guard !isEnded, abs(panel.frame.height - height) > 0.5, let frame = place(height) else { return }
        panel.setFrame(frame, display: true)
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]) { [weak self] event in
            guard let self, event.window !== panel else { return event }
            end(keeping: true)
            return event
        }
        observe(NSApplication.didResignActiveNotification, of: NSApp)
        observe(NSWindow.willCloseNotification, of: parent)
        observe(NSWindow.didResizeNotification, of: parent)
    }

    private func observe(_ name: Notification.Name, of object: AnyObject?) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end(keeping: true) }
            })
    }
}

final class VoiceNamePanel: AnchoredPanel {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    init() {
        super.init(label: localized("Name this voice"), takesKeyboard: true)
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        let root = NSView()
        root.addSubview(host)
        contentView = root
    }

    func setContent(_ view: some View) {
        host.rootView = AnyView(view)
    }

    var fittingHeight: CGFloat {
        host.frame.size.width = ReaderSize.namePanel
        return host.fittingSize.height
    }
}

private struct VoiceNameView: View {
    let namer: VoiceNamer
    @Bindable var draft: NamingDraft
    let finish: (_ keeping: Bool) -> Void
    let resized: (CGFloat) -> Void
    @FocusState private var isFocused: Bool

    private var suggestions: [SuggestedName] { namer.suggestions(for: draft) }

    var body: some View {
        let suggestions = suggestions
        let twin = namer.twin(for: draft)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.space2) {
                TextField(text: $draft.typed, prompt: Text(verbatim: draft.placeholder).foregroundStyle(Color(.text3)))
                {
                    Text("This voice’s name", bundle: .module)
                }
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($isFocused)
                .padding(.horizontal, 9)
                .fieldFrame(isFocused: isFocused, isInvalid: false)
                .onSubmit(submit)
                .onExitCommand { finish(false) }
                .onKeyPress(.downArrow) { move(1, among: suggestions) }
                .onKeyPress(.upArrow) { move(-1, among: suggestions) }
                .onChange(of: draft.typed) { draft.highlighted = nil }
                .accessibilityLabel(Text("This voice’s name", bundle: .module))
                Button(action: submit) {
                    twin == nil ? Text(draft.verb) : Text("Merge", bundle: .module)
                }
                .buttonStyle(.bilby(.primary))
                .disabled(!draft.hasChanged)
            }
            if let twin {
                Text(namer.consequence(of: draft, twin: twin))
                    .textStyle(.small)
                    .foregroundStyle(Color(.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Spacing.space2)
            } else {
                notes
            }
            if !suggestions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                        SuggestionRow(suggestion: suggestion, isHighlighted: draft.highlighted == index) {
                            choose(suggestion)
                        }
                    }
                }
                .padding(.top, Spacing.space2)
                .padding(.horizontal, -Spacing.space1)
                .padding(.bottom, -Spacing.space1)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Suggested names", bundle: .module))
            }
        }
        .padding(Spacing.space3)
        .frame(width: ReaderSize.namePanel, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background { MenuBackground() }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            resized($0)
        }
        .onChange(of: twin) { _, twin in
            if let twin { namer.meetings.announce(namer.consequence(of: draft, twin: twin), .medium) }
        }
        .onAppear { isFocused = true }
    }

    @ViewBuilder private var notes: some View {
        VStack(alignment: .leading, spacing: Spacing.space1) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.space3) {
                Text(draft.passages == 1 ? localized("1 passage") : localized("\(draft.passages) passages"))
                    .foregroundStyle(Color(.text2))
                Spacer(minLength: 0)
                if draft.sample != nil, namer.canSample {
                    Button {
                        namer.toggleSample(of: draft)
                    } label: {
                        namer.playback.sample == nil
                            ? Text("Play a sample", bundle: .module) : Text("Stop", bundle: .module)
                    }
                    .buttonStyle(.bilbyLink)
                    .accessibilityLabel(
                        namer.playback.sample == nil
                            ? Text("Play a sample", bundle: .module) : Text("Stop the sample", bundle: .module))
                }
            }
            ForEach(namer.joined(to: draft), id: \.self) { voice in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.space3) {
                    Text("Also includes \(namer.ownName(of: voice))", bundle: .module)
                        .foregroundStyle(Color(.text2))
                    Spacer(minLength: 0)
                    Button {
                        namer.separate(voice)
                    } label: {
                        Text("Separate", bundle: .module)
                    }
                    .buttonStyle(.bilbyLink)
                    .accessibilityLabel(Text("Separate \(namer.ownName(of: voice))", bundle: .module))
                }
            }
        }
        .textStyle(.small)
        .monospacedDigit()
        .padding(.top, Spacing.space2)
    }

    private func choose(_ suggestion: SuggestedName) {
        draft.highlighted = nil
        draft.typed = suggestion.name
        if namer.twin(for: draft) == nil { submit() }
    }

    private func move(_ step: Int, among suggestions: [SuggestedName]) -> KeyPress.Result {
        guard !suggestions.isEmpty else { return .ignored }
        let next = (draft.highlighted ?? (step > 0 ? -1 : suggestions.count)) + step
        draft.highlighted = next < 0 || next >= suggestions.count ? nil : next
        if let index = draft.highlighted { namer.announce(suggestions[index]) }
        return .handled
    }

    private func submit() {
        if namer.finishes(draft, among: suggestions) { finish(true) }
    }
}

private struct SuggestionRow: View {
    let suggestion: SuggestedName
    let isHighlighted: Bool
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: Spacing.space3) {
                Text(suggestion.name)
                    .textStyle(.body)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if suggestion.isHere {
                    Text("in this meeting", bundle: .module)
                        .textStyle(.small)
                        .foregroundStyle(Color(.text3))
                }
            }
            .padding(.leading, ReaderSize.nameRowInset)
            .padding(.trailing, Spacing.space2)
            .frame(height: ReaderSize.nameRow)
            .background(
                isHighlighted || isHovered ? Color(.bgPress) : .clear, in: .rect(cornerRadius: Radius.option)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
