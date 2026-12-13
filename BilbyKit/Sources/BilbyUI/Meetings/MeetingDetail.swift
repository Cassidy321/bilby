import BilbyCore
import BilbyEngines
import SwiftUI

struct MeetingDetail: View {
    let meetings: MeetingsModel
    let navigation: AppNavigation
    let focusList: () -> Void

    private var engines: EnginesModel { meetings.engines }

    var body: some View {
        if let invitation = meetings.invitation {
            EmptyColumn(title: Text(invitation.title), message: Text(invitation.message))
        } else if let meeting = meetings.selected {
            MeetingPage(meetings: meetings, meeting: meeting, navigation: navigation, focusList: focusList)
                .id(meeting.id)
        } else if engines.isLoaded, engines.settings.engines.isEmpty {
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
        let id: UUID
        let version: TranscriptionResult?
        let isImporting: Bool
    }

    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation
    let focusList: () -> Void

    private var isImporting: Bool { meetings.jobs[meeting.id]?.isImporting == true }

    var body: some View {
        ReaderView(
            header: MeetingHeader(meetings: meetings, meeting: meeting, navigation: navigation, focusList: focusList),
            layout: meetings.text(of: meeting.id)?.layout
        )
        .task(id: ReadKey(id: meeting.id, version: meeting.transcription.result, isImporting: isImporting)) {
            guard !isImporting else { return }
            await meetings.read(meeting)
        }
        .toolbar {
            MeetingActions(meetings: meetings, meeting: meeting, navigation: navigation)
        }
    }
}

private struct MeetingHeader: View {
    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation
    let focusList: () -> Void

    private var isTranscribing: Bool {
        if case .transcribing = meetings.jobs[meeting.id]?.step { true } else { false }
    }

    private var facts: String {
        let hasTranscript = meetings.hasTranscript(meeting)
        let day = Wording.capitalized(Wording.day(meeting.createdAt, now: .now))
        let file = hasTranscript ? nil : meeting.origin.fileName.map(Wording.shortened)
        return ([day] + meetings.facts(of: meeting) + [file].compactMap { $0 }).joined(separator: " · ")
    }

    private var origin: String? {
        (meeting.transcription.result?.engine ?? meetings.text(of: meeting.id)?.engine).map(meetings.origin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(meeting.title)
                .textStyle(.title)
                .foregroundStyle(Color(.text))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 6)
            Text(facts)
                .textStyle(.body)
                .monospacedDigit()
                .foregroundStyle(Color(.text2))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(meeting.origin.fileName ?? "")
            if let origin {
                Text(origin)
                    .textStyle(.small)
                    .foregroundStyle(Color(.text3))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Spacing.space1)
            }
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
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, ReaderSize.margin)
        .padding(.top, ReaderSize.top)
    }

    private func perform(_ action: StatusCard.Action) {
        meetings.perform(action, on: meeting.id, navigation: navigation)
    }
}

private struct MeetingActions: ToolbarContent {
    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation

    var body: some ToolbarContent {
        if meetings.hasTranscript(meeting) {
            ColumnItem {
                CopyButton(meetings: meetings, meeting: meeting)
                    .disabled(!navigation.isMainWindowFree)
            }
        }
        ColumnItem {
            MoreButton(meetings: meetings, meeting: meeting, navigation: navigation)
                .disabled(!navigation.isMainWindowFree)
                .padding(.trailing, Spacing.space1)
        }
    }
}

private struct ColumnItem<Content: View>: ToolbarContent {
    @ViewBuilder let content: Content

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .primaryAction) { content }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { content }
        }
    }
}

private struct CopyButton: View {
    let meetings: MeetingsModel
    let meeting: Meeting

    private var isCopied: Bool { meetings.copiedID == meeting.id }

    var body: some View {
        Button {
            meetings.copyTranscript(of: meeting.id)
        } label: {
            ZStack {
                Text("Copy Transcript", bundle: .module)
                    .opacity(isCopied ? 0 : 1)
                Text("Copied", bundle: .module)
                    .opacity(isCopied ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.bilby(isSmall: true))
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
            Image(systemName: "ellipsis")
                .icon(IconSize.regular, weight: .semibold)
        }
        .buttonStyle(.bilbyIcon(width: ControlHeight.regular, height: ControlHeight.small))
        .background { if menu.isOpen { RoundedRectangle(cornerRadius: Radius.control).fill(Color(.bgHover)) } }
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
            label: localized("Meeting actions"), placement: .trailingButton)
    }
}

@MainActor
enum MeetingMenu {
    static func entries(meetings: MeetingsModel, meeting: Meeting, navigation: AppNavigation) -> [MenuEntry] {
        [
            .item(
                MenuItem(
                    title: localized("Transcribe Again"), symbol: "arrow.clockwise",
                    isEnabled: meetings.canRetranscribe(meeting)
                ) { meetings.retranscribe(meeting.id, navigation: navigation) }),
            .item(
                MenuItem(
                    title: localized("Show in Finder"), symbol: "folder", shortcut: "⇧⌘R",
                    isEnabled: meetings.jobs[meeting.id]?.isImporting != true
                ) { meetings.showInFinder(meeting.id) }),
        ]
    }
}
