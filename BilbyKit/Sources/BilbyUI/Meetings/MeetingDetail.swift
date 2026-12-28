import AppKit
import BilbyCore
import BilbyEngines
import SwiftUI

struct MeetingDetail: View {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let playback: PlaybackModel
    let navigation: AppNavigation
    let focusList: () -> Void

    private var engines: EnginesModel { meetings.engines }

    var body: some View {
        if let invitation = meetings.invitation {
            EmptyColumn(title: Text(invitation.title), message: Text(invitation.message))
        } else if meetings.isRecordingInFront {
            if let current = recording.current {
                RecordingView(recording: current, model: recording, engines: engines)
                    .id(current.id)
            } else {
                RecordingSetup(
                    permissions: recording.permissions, record: recording.startFromSetup,
                    cancel: meetings.closeRecording)
            }
        } else if let meeting = meetings.shownMeeting {
            MeetingPage(
                meetings: meetings, playback: playback, meeting: meeting, navigation: navigation, focusList: focusList
            )
            .id(meeting.id)
        } else if meetings.section == .meetings, engines.isLoaded, engines.settings.engines.isEmpty {
            EmptyColumn(
                title: Text("Connect a transcription engine", bundle: .module),
                message: Text(
                    "Bilby sends the audio to the service you choose: Mistral, Groq, a server on your network, or any service compatible with the OpenAI API. You need a key from that service, except for a server on your network.",
                    bundle: .module),
                action: ("Add an Engine…", navigation.addEngine))
        } else {
            Color.clear
                .accessibilityHidden(true)
        }
    }
}

private struct MeetingPage: View {
    private struct ReadKey: Equatable {
        let reading: Reading.Key
        let isImporting: Bool
    }

    let meetings: MeetingsModel
    let playback: PlaybackModel
    let meeting: Meeting
    let navigation: AppNavigation
    let focusList: () -> Void
    @State private var follower: TranscriptFollower
    @State private var namer: VoiceNamer
    @State private var corrector: Corrector

    init(
        meetings: MeetingsModel, playback: PlaybackModel, meeting: Meeting, navigation: AppNavigation,
        focusList: @escaping () -> Void
    ) {
        self.meetings = meetings
        self.playback = playback
        self.meeting = meeting
        self.navigation = navigation
        self.focusList = focusList
        _follower = State(initialValue: TranscriptFollower(playback: playback, meeting: meeting.id))
        _namer = State(initialValue: VoiceNamer(meetings: meetings, playback: playback, meeting: meeting.id))
        _corrector = State(initialValue: Corrector(meetings: meetings, playback: playback, meeting: meeting.id))
    }

    private var canName: Bool { meetings.canName(meeting.id) }

    private var canCorrect: Bool { meetings.canCorrect(meeting.id) }

    private var isImporting: Bool { meetings.jobs[meeting.id]?.isImporting == true }

    private var play: ((TimeInterval) -> Void)? { playback.canPlay ? { playback.play(from: $0) } : nil }

    var body: some View {
        ReaderView(
            header: MeetingHeader(
                meetings: meetings, meeting: meeting, navigation: navigation, play: play, focusList: focusList),
            player: meetings.playable(meeting).map { _ in
                PlayerBar(playback: playback, meetings: meetings, id: meeting.id)
            },
            layout: meetings.text(of: meeting.id)?.layout,
            play: play, follower: follower, namer: namer, canName: canName, corrector: corrector,
            canCorrect: canCorrect,
            notice: meetings.namesNotSaved[meeting.id].map {
                AnyView(NotSavedNotice(meetings: meetings, id: meeting.id, text: $0))
            }
        )
        .background(FollowPlayback(playback: playback, follower: follower))
        .onAppear {
            meetings.voiceNamer = namer
            meetings.corrector = corrector
        }
        .onDisappear {
            namer.close()
            corrector.close()
        }
        .onChange(of: canName) { Task { MainMenu.refreshShortcuts() } }
        .onChange(of: canCorrect) { Task { MainMenu.refreshShortcuts() } }
        .task(id: ReadKey(reading: meetings.readingKey(of: meeting), isImporting: isImporting)) {
            guard !isImporting else { return }
            await meetings.read(meeting)
        }
    }
}

private struct MeetingHeader: View {
    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation
    let play: ((TimeInterval) -> Void)?
    let focusList: () -> Void
    @State private var isNarrow = false

    private var isTranscribing: Bool {
        switch meetings.jobs[meeting.id]?.step {
        case .transcribing, .transcribingCall: true
        default: false
        }
    }

    private var facts: String {
        let hasTranscript = meetings.hasTranscript(meeting)
        let day = Wording.capitalized(Wording.day(meeting.createdAt, now: .now))
        let file = hasTranscript ? nil : meeting.origin.fileName.map(Wording.shortened)
        return ([day] + meetings.facts(of: meeting) + [file].compactMap { $0 }).joined(separator: " · ")
    }

    private var origin: String? {
        let origin = (meeting.transcription.result?.engine ?? meetings.text(of: meeting.id)?.engine)
            .map(meetings.origin)
        let corrected = meetings.text(of: meeting.id)?.layout.correctedCount ?? 0
        guard let origin, corrected > 0 else { return origin }
        let count =
            corrected == 1 ? localized("1 passage corrected") : localized("\(corrected) passages corrected")
        return "\(origin) · \(count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.space4) {
                MeetingTitleView(meetings: meetings, meeting: meeting, focusList: focusList)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !meeting.isDeleted {
                    HStack(spacing: Spacing.space2) {
                        if meetings.hasTranscript(meeting) {
                            CopyButton(meetings: meetings, meeting: meeting, showsLabel: !isNarrow)
                        }
                        MoreButton(meetings: meetings, meeting: meeting, navigation: navigation)
                    }
                    .fixedSize()
                    .disabled(!navigation.isMainWindowFree)
                    .alignmentGuide(.firstTextBaseline) {
                        $0[VerticalAlignment.center] + ReaderSize.titleCapitals / 2
                    }
                }
            }
            .padding(.bottom, 6)
            Text(facts)
                .textStyle(.body)
                .monospacedDigit()
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
                .help(meeting.origin.fileName ?? "")
            if let origin {
                Text(origin)
                    .textStyle(.small)
                    .foregroundStyle(Color(.text3))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Spacing.space1)
            }
            RecordingNotes(notes: meetings.notes(of: meeting.id), play: play)
            VoiceNamesNote(meetings: meetings, id: meeting.id)
            if meeting.isDeleted {
                DeletedCard(meetings: meetings, meeting: meeting, navigation: navigation, giveFocusBack: focusList)
                    .padding(.top, ReaderSize.textGap)
            } else {
                TimelineView(.animation(minimumInterval: 1, paused: !isTranscribing)) { _ in
                    if let card = meetings.card(for: meeting, now: .now) {
                        StatusCardView(
                            card: card, canAddEngine: !meetings.engines.settings.isReadOnly, perform: perform,
                            giveFocusBack: focusList
                        )
                        .padding(.top, ReaderSize.textGap)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < ReaderSize.compactHeader
        } action: {
            isNarrow = $0
        }
        .padding(.top, ReaderSize.top)
    }

    private func perform(_ action: StatusCard.Action) {
        meetings.perform(action, on: meeting.id, navigation: navigation)
    }
}

private struct RecordingNotes: View {
    let notes: [RecordingNote]
    let play: ((TimeInterval) -> Void)?

    private func text(of note: RecordingNote) -> AttributedString {
        var text = TimeLink.text(RecordingText.note(note))
        for (link, range) in text.runs[\.link] where link != nil {
            if play == nil {
                text[range].link = nil
            } else {
                text[range].underlineStyle = Text.LineStyle(pattern: .solid, color: Color(.controlBorder))
            }
            text[range].foregroundColor = Color(.text2)
        }
        return text
    }

    var body: some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(notes, id: \.self) { note in
                    HStack(spacing: 9) {
                        StatusIcon(badge: .warning)
                        Text(text(of: note))
                            .textStyle(.body)
                            .monospacedDigit()
                            .foregroundStyle(Color(.text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .warningBanner()
            .environment(\.openURL, OpenURLAction(handler: open))
        }
    }

    private func open(_ link: URL) -> OpenURLAction.Result {
        guard let time = TimeLink.time(of: link) else { return .systemAction }
        play?(time)
        return .handled
    }
}

private struct NotSavedNotice: View {
    let meetings: MeetingsModel
    let id: UUID
    let text: String

    var body: some View {
        HStack(spacing: 9) {
            StatusIcon(badge: .failure)
            Text(text)
                .textStyle(.body)
                .foregroundStyle(Color(.text))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                meetings.retryNames(of: id)
            } label: {
                Text("Try Again", bundle: .module)
            }
            .buttonStyle(.bilby(size: .small))
            .fixedSize()
        }
        .padding(.vertical, 6)
        .padding(.leading, Spacing.space3)
        .padding(.trailing, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.card)
            shape.fill(Color(.bgPanel))
                .shadow(color: Color(.shadow), radius: 16, y: 12)
            shape.stroke(Color(.separator))
        }
        .accessibilityElement(children: .contain)
    }
}

private struct VoiceNamesNote: View {
    let meetings: MeetingsModel
    let id: UUID

    private var hasPlayer: Bool {
        meetings.meeting(id).flatMap(meetings.playable) != nil
    }

    private var text: String? {
        if let notSaved = meetings.namesNotSaved[id], !hasPlayer { return notSaved }
        return switch meetings.voiceEditing(of: id)?.state {
        case .setAside:
            localized("What you corrected or named no longer matches this transcript, so it wasn’t applied.")
        case .unreadable:
            localized("Bilby can’t read your corrections and voice names right now, so they can’t be changed.")
        case .newer:
            localized(
                "Your corrections and voice names come from a newer Bilby. Update Bilby to see and change them.")
        case .writable, nil: nil
        }
    }

    var body: some View {
        if let text {
            HStack(spacing: 9) {
                StatusIcon(badge: .warning)
                Text(text)
                    .textStyle(.body)
                    .foregroundStyle(Color(.text))
                    .fixedSize(horizontal: false, vertical: true)
                if meetings.namesNotSaved[id] != nil, !hasPlayer {
                    Button {
                        meetings.retryNames(of: id)
                    } label: {
                        Text("Try Again", bundle: .module)
                    }
                    .buttonStyle(.bilby(size: .small))
                    .fixedSize()
                }
            }
            .warningBanner()
        }
    }
}

extension View {
    fileprivate func warningBanner() -> some View {
        padding(.vertical, Spacing.space2)
            .padding(.horizontal, Spacing.space3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.warnBg), in: .rect(cornerRadius: Radius.row))
            .padding(.top, ReaderSize.noteGap)
    }
}

private struct MeetingTitleView: View {
    let meetings: MeetingsModel
    let meeting: Meeting
    let focusList: () -> Void

    var body: some View {
        if meetings.renamingID == meeting.id {
            TitleEditor(label: localized("Meeting title"), title: meeting.title) { typed, byKeyboard in
                meetings.endRenaming(meeting.id, keeping: typed)
                if byKeyboard { focusList() }
            }
        } else {
            Text(meeting.title)
                .textStyle(.title)
                .foregroundStyle(Color(.text))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .overlay(DoubleClick(action: rename).accessibilityHidden(true))
                .accessibilityActions {
                    if meetings.canRename(meeting) {
                        Button(action: rename) { Text("Rename", bundle: .module) }
                    }
                }
        }
    }

    private func rename() {
        meetings.startRenaming(meeting.id)
    }
}

private struct DoubleClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Catcher {
        let view = Catcher()
        view.action = action
        return view
    }

    func updateNSView(_ view: Catcher, context: Context) {
        view.action = action
    }

    final class Catcher: NSView {
        var action: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { action?() }
        }
    }
}

private struct CopyButton: View {
    let meetings: MeetingsModel
    let meeting: Meeting
    let showsLabel: Bool

    private var isCopied: Bool { meetings.copiedID == meeting.id }

    var body: some View {
        Button {
            meetings.copyTranscript(of: meeting.id)
        } label: {
            HStack(spacing: 5) {
                Icon(isCopied ? .check : .copy, side: IconSize.regular)
                if showsLabel {
                    ZStack(alignment: .leading) {
                        Text("Copy", bundle: .module)
                            .opacity(isCopied ? 0 : 1)
                        Text("Copied", bundle: .module)
                            .opacity(isCopied ? 1 : 0)
                    }
                }
            }
        }
        .buttonStyle(showsLabel ? .bilby : .bilbySquare())
        .accessibilityLabel(Text("Copy Transcript", bundle: .module))
        .disabled(meetings.text(of: meeting.id) == nil)
        .help(Text("Copy the whole transcript as plain text (⇧⌘C)", bundle: .module))
    }
}

private struct MoreButton: View {
    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation
    @State private var menu = MenuPresenter()

    var body: some View {
        Button(action: showMenu) {
            Icon(.more, side: IconSize.regular)
        }
        .buttonStyle(.bilbySquare(isOpen: menu.isOpen))
        .menuAnchor(menu)
        .onKeyPress(keys: [.downArrow]) { _ in
            showMenu()
            return .handled
        }
        .help(Text("Meeting actions", bundle: .module))
        .accessibilityLabel(Text("Meeting actions", bundle: .module))
        .accessibilityHint(Text("Opens a list of choices", bundle: .module))
    }

    private func showMenu() {
        menu.open(
            MeetingMenu.entries(meetings: meetings, meeting: meeting, navigation: navigation),
            label: localized("Meeting actions"), placement: .actionsButton)
    }
}

@MainActor
enum MeetingMenu {
    static func entries(meetings: MeetingsModel, meeting: Meeting, navigation: AppNavigation) -> [MenuEntry] {
        [
            .item(
                MenuItem(title: localized("Rename"), icon: .pencil, isEnabled: meetings.canRename(meeting)) {
                    meetings.startRenaming(meeting.id)
                }),
            .item(
                MenuItem(
                    title: localized("Transcribe Again"), icon: .retry,
                    isEnabled: meetings.canRetranscribe(meeting)
                ) { meetings.retranscribe(meeting.id, navigation: navigation) }),
            .item(
                MenuItem(
                    title: localized("Show in Finder"), icon: .folder, shortcut: "⇧⌘R",
                    isEnabled: meetings.jobs[meeting.id]?.isImporting != true
                ) { meetings.showInFinder(meeting.id) }),
            .separator,
            .item(
                MenuItem(
                    title: localized("Delete"), icon: .trash, shortcut: "⌘⌫"
                ) {
                    meetings.moveToTrash(meeting.id)
                }),
        ]
    }
}
