import AppKit
import BilbyCore
import Observation
import SwiftUI

@MainActor
@Observable
final class NamingDraft {
    let voice: Voice
    let place: Int
    var madeOn: Date?
    var isMoving = false
    var speakers: [Voice] = []
    let given: String?
    let placeholder: String
    let passages: Int
    let sample: ClosedRange<TimeInterval>?
    var typed: String
    var highlighted: Int?

    init(voice: Voice, place: Int, names: VoiceNames, passages: Int, sample: ClosedRange<TimeInterval>?) {
        self.voice = voice
        self.place = place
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
    private var session: PanelSession?
    private(set) var openDraft: NamingDraft?

    init(meetings: MeetingsModel, playback: PlaybackModel, meeting: UUID) {
        self.meetings = meetings
        self.playback = playback
        self.meeting = meeting
    }

    var isOpen: Bool { session != nil }

    func close() {
        session?.end(keeping: true)
    }

    func open(_ head: Head, moving: Bool = false) {
        session?.end(keeping: true)
        meetings.finishTyping()
        guard meetings.canName(meeting), let reader, let text = meetings.text(of: meeting),
            let place = reader.transcript?.placeIndex(at: head.line.location)
        else { return }
        reader.showNow(head.line)
        reader.layoutSubtreeIfNeeded()
        guard let window = reader.window, let anchor = reader.panelAnchor(of: head.name) else { return }
        let draft = Self.draft(of: head, at: place, in: text)
        let session = PanelSession(
            label: localized("Name this voice"), takesTyping: true, anchor: anchor, floor: reader.panelFloor,
            parent: window
        ) { [weak self] keeping, byKeyboard in
            self?.ended(keeping: keeping, byKeyboard: byKeyboard)
        }
        self.session = session
        show(draft, of: head, in: session)
        meetings.endTyping = { [weak session] in session?.end(keeping: true) }
        meetings.isNamingVoice = true
        session.begin()
        if moving { showSpeakers(of: draft, byKeyboard: true) }
    }

    func showSpeakers(of draft: NamingDraft, byKeyboard: Bool) {
        draft.speakers = meetings.speakers(of: meeting)
        let current = currentSpeaker(of: draft)
        draft.highlighted = byKeyboard ? draft.speakers.firstIndex { $0 == current } ?? 0 : nil
        draft.isMoving = true
        session?.title = Self.movingTitle
        guard byKeyboard, let current else { return meetings.announce(Self.movingTitle, .medium) }
        meetings.announce("\(Self.movingTitle) \(name(of: current)), \(localized("selected"))", .medium)
    }

    func showName(of draft: NamingDraft) {
        draft.highlighted = nil
        draft.isMoving = false
        if let head = reader?.namedHead { session?.title = reader?.namingTitle(of: head) ?? draft.placeholder }
    }

    nonisolated static var movingTitle: String { localized("This passage is by…") }

    fileprivate func currentSpeaker(of draft: NamingDraft) -> Voice? {
        meetings.text(of: meeting)?.names.root(of: draft.voice)
    }

    fileprivate func name(of voice: Voice) -> String {
        meetings.text(of: meeting)?.names.name(of: voice) ?? voice.name
    }

    private static func draft(of head: Head, at place: Int, in text: TranscriptText) -> NamingDraft {
        let draft = NamingDraft(
            voice: head.voice, place: place, names: text.names, passages: text.layout.turnCount(of: head.voice),
            sample: text.longestPassage(of: head.voice))
        draft.madeOn = text.transcript.createdAt
        return draft
    }

    private func show(_ draft: NamingDraft, of head: Head, in session: PanelSession) {
        session.setContent(
            VoiceNameView(namer: self, draft: draft) { [weak session] keeping in
                session?.end(keeping: keeping, byKeyboard: true)
            } resized: { [weak session] height in
                session?.fit(height)
            })
        session.title = reader?.namingTitle(of: head) ?? draft.placeholder
        openDraft = draft
        reader?.namedHead = head
    }

    func give(_ draft: NamingDraft, to voice: Voice?, byKeyboard: Bool) {
        if voice != nil { session?.end(keeping: false) }
        let given = meetings.give(draft.place, of: meeting, to: voice, madeOn: draft.madeOn)
        guard let reader, let text = meetings.text(of: meeting), let place = text.layout.places[safe: draft.place]
        else { return session?.end(keeping: false) ?? () }
        reader.show(text.layout)
        if voice == nil {
            guard let session, given != nil, let head = text.layout.head(of: place),
                head.line.location == place.range.location
            else { return session?.end(keeping: false, byKeyboard: byKeyboard) ?? () }
            return show(Self.draft(of: head, at: draft.place, in: text), of: head, in: session)
        }
        guard byKeyboard else { return }
        reader.window?.makeFirstResponder(reader)
        reader.setSelectedRange(NSRange(location: place.range.location, length: 0))
    }

    func openAtPlayback() {
        guard let text = meetings.text(of: meeting), let reader, let layout = reader.transcript else { return }
        if let place = reader.engineTextPlace, layout.places.indices.contains(place),
            let head = layout.head(of: layout.places[place])
        {
            return open(head)
        }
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

    private func ended(keeping: Bool, byKeyboard: Bool) {
        let draft = openDraft
        session = nil
        openDraft = nil
        meetings.endTyping = nil
        meetings.isNamingVoice = false
        if playback.sample != nil { playback.endSample() }
        if keeping, let draft, !draft.isMoving, draft.hasChanged {
            if let twin = meetings.twin(of: draft.voice, in: meeting, typed: draft.typed) {
                meetings.merge(draft.voice, into: twin, of: meeting)
            } else {
                meetings.name(draft.voice, of: meeting, as: draft.typed)
            }
        }
        guard let reader else { return }
        let head = reader.namedHead
        reader.namedHead = nil
        guard byKeyboard, let head else { return }
        reader.window?.makeFirstResponder(reader)
        reader.setSelectedRange(NSRange(location: head.name.location, length: 0))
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
        Group {
            if draft.isMoving {
                SpeakersView(namer: namer, draft: draft, finish: finish)
            } else {
                naming
            }
        }
        .padding(Spacing.space3)
        .frame(width: ReaderSize.panel, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background { MenuBackground() }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            resized($0)
        }
    }

    @ViewBuilder private var naming: some View {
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
                .onKeyPress(.rightArrow) { leaveField(among: suggestions) }
                .onChange(of: draft.typed) { draft.highlighted = nil }
                .accessibilityLabel(Text("This voice’s name", bundle: .module))
                Button(action: submit) {
                    twin == nil ? Text(draft.verb) : Text("Merge", bundle: .module)
                }
                .buttonStyle(.bilby(.primary, size: .field))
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
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Suggested names", bundle: .module))
            }
            PanelFoot {
                PanelRow(isHighlighted: draft.highlighted == suggestions.count) {
                    namer.showSpeakers(of: draft, byKeyboard: false)
                } label: {
                    Text("This passage is by someone else", bundle: .module)
                } trailing: {
                    Image(systemName: "chevron.right")
                        .icon(IconSize.chevron, weight: .semibold)
                        .foregroundStyle(Color(.text3))
                        .accessibilityHidden(true)
                }
            }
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
        let rows = suggestions.count + 1
        let next = (draft.highlighted ?? (step > 0 ? -1 : rows)) + step
        draft.highlighted = next < 0 || next >= rows ? nil : next
        if let index = draft.highlighted {
            if suggestions.indices.contains(index) {
                namer.announce(suggestions[index])
            } else {
                namer.meetings.announce(localized("This passage is by someone else"), .medium)
            }
        }
        return .handled
    }

    private func leaveField(among suggestions: [SuggestedName]) -> KeyPress.Result {
        guard draft.highlighted == suggestions.count else { return .ignored }
        namer.showSpeakers(of: draft, byKeyboard: true)
        return .handled
    }

    private func submit() {
        if draft.highlighted == suggestions.count { return namer.showSpeakers(of: draft, byKeyboard: true) }
        if namer.finishes(draft, among: suggestions) { finish(true) }
    }
}

private struct SpeakersView: View {
    let namer: VoiceNamer
    @Bindable var draft: NamingDraft
    let finish: (_ keeping: Bool) -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        let current = namer.currentSpeaker(of: draft)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Button {
                    namer.showName(of: draft)
                } label: {
                    Image(systemName: "chevron.left")
                        .icon(IconSize.chevron, weight: .semibold)
                }
                .buttonStyle(.bilbyIcon(width: 24, height: 24))
                .focusable(false)
                .accessibilityLabel(Text("Back", bundle: .module))
                Text(VoiceNamer.movingTitle)
                    .textStyle(.strong)
                    .foregroundStyle(Color(.text))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.top, -Spacing.space1)
            VStack(spacing: 0) {
                ForEach(Array(draft.speakers.enumerated()), id: \.element) { index, voice in
                    PanelRow(
                        isHighlighted: draft.highlighted == index, isChecked: voice == current,
                        hovered: { draft.highlighted = $0 ? index : nil }
                    ) {
                        namer.give(draft, to: voice, byKeyboard: false)
                    } label: {
                        Text(namer.name(of: voice))
                    }
                }
            }
            .padding(.top, Spacing.space2)
            .padding(.horizontal, -Spacing.space1)
            PanelFoot {
                PanelRow(
                    isHighlighted: draft.highlighted == draft.speakers.count, isChecked: false,
                    hovered: { draft.highlighted = $0 ? draft.speakers.count : nil }
                ) {
                    namer.give(draft, to: nil, byKeyboard: false)
                } label: {
                    Text("New Voice", bundle: .module)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.leftArrow) {
            namer.showName(of: draft)
            return .handled
        }
        .onKeyPress(keys: [.return, .space], phases: .down) { _ in
            choose()
            return .handled
        }
        .onExitCommand { finish(false) }
        .onAppear { isFocused = true }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let rows = draft.speakers.count + 1
        let next = min(max((draft.highlighted ?? (step > 0 ? -1 : rows)) + step, 0), rows - 1)
        draft.highlighted = next
        let current = namer.currentSpeaker(of: draft)
        if let voice = draft.speakers[safe: next] {
            let name = namer.name(of: voice)
            namer.meetings.announce(voice == current ? name + ", " + localized("selected") : name, .medium)
        } else {
            namer.meetings.announce(localized("New Voice"), .medium)
        }
        return .handled
    }

    private func choose() {
        guard let index = draft.highlighted else { return }
        namer.give(draft, to: draft.speakers[safe: index], byKeyboard: true)
    }
}

private struct PanelFoot<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 1)
            content
                .padding(.horizontal, Spacing.space2)
                .padding(.top, Spacing.space1)
        }
        .padding(.top, Spacing.space2)
        .padding(.horizontal, -Spacing.space3)
        .padding(.bottom, -Spacing.space2)
    }
}

private struct PanelRow<Label: View, Trailing: View>: View {
    let isHighlighted: Bool
    var isChecked: Bool?
    var hovered: ((Bool) -> Void)?
    let choose: () -> Void
    @ViewBuilder let label: Label
    @ViewBuilder let trailing: Trailing
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 6) {
                if let isChecked {
                    ZStack {
                        if isChecked {
                            Image(systemName: "checkmark")
                                .icon(IconSize.checkmark, weight: .semibold)
                                .foregroundStyle(Color(.text))
                        }
                    }
                    .frame(width: IconSize.slot, height: IconSize.slot)
                }
                label
                    .textStyle(.body)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .padding(.leading, isChecked == nil ? ReaderSize.nameRowInset : Spacing.space2)
            .padding(.trailing, Spacing.space2)
            .frame(height: ReaderSize.nameRow)
            .background(
                isHighlighted || isHovered ? Color(.bgPress) : .clear, in: .rect(cornerRadius: Radius.option)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovering in
            if let hovered { hovered(isHovering) } else { isHovered = isHovering }
        }
        .accessibilityAddTraits(isChecked == true ? .isSelected : [])
    }
}

extension PanelRow where Trailing == EmptyView {
    init(
        isHighlighted: Bool, isChecked: Bool? = nil, hovered: ((Bool) -> Void)? = nil, choose: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) {
        self.init(
            isHighlighted: isHighlighted, isChecked: isChecked, hovered: hovered, choose: choose, label: label
        ) { EmptyView() }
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
