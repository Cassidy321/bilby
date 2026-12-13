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
    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation
    let focusList: () -> Void

    private var isTranscribing: Bool {
        if case .transcribing = meetings.jobs[meeting.id]?.step { true } else { false }
    }

    private var facts: String {
        let isDone = meeting.transcription.state == .done && meetings.jobs[meeting.id] == nil
        let day = Wording.capitalized(Wording.day(meeting.createdAt, now: .now))
        let file = isDone ? nil : meeting.origin.fileName.map(Wording.shortened)
        return ([day] + meetings.facts(of: meeting) + [file].compactMap { $0 }).joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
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
                if let result = meeting.transcription.result, meetings.jobs[meeting.id] == nil {
                    Text(meetings.origin(of: result))
                        .textStyle(.small)
                        .foregroundStyle(Color(.text3))
                        .padding(.top, Spacing.space1)
                }
                TimelineView(.animation(minimumInterval: 1, paused: !isTranscribing)) { _ in
                    if let card = meetings.card(for: meeting, now: .now) {
                        StatusCardView(
                            card: card, canAddEngine: !meetings.engines.settings.isReadOnly, perform: perform,
                            giveFocusBack: focusList)
                    }
                }
                .padding(.top, 22)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 40)
            .padding(.top, 26)
            .padding(.bottom, 40)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func perform(_ action: StatusCard.Action) {
        meetings.perform(action, on: meeting.id, navigation: navigation)
    }
}

extension MeetingsModel {
    func perform(_ action: StatusCard.Action, on id: UUID, navigation: AppNavigation) {
        switch action {
        case .cancel, .cancelImport: cancel(id)
        case .transcribe, .retry: transcribe([id], with: engines.defaultEngine)
        case .addEngine: navigation.addEngine(toTranscribe: [id])
        }
    }

    func importFiles(_ files: [URL], navigation: AppNavigation) {
        let ids = importFiles(files)
        guard !ids.isEmpty, engines.isLoaded, engines.settings.engines.isEmpty, !engines.settings.isReadOnly else {
            return
        }
        navigation.addEngine(toTranscribe: ids)
    }
}
