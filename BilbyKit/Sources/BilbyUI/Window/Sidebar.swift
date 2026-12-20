import SwiftUI

struct Sidebar: View {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let navigation: AppNavigation
    let updates: UpdateModel

    var body: some View {
        VStack(spacing: 0) {
            SelectionList(
                label: localized("Sections"), ids: meetings.sections,
                selection: Binding {
                    meetings.section
                } set: { section in
                    section.map(meetings.show)
                },
                spoken: \.title
            ) {
                VStack(spacing: 2) {
                    ForEach(meetings.sections) { section in
                        SectionRow(
                            title: section.title, symbol: section.symbol,
                            isSelected: meetings.section == section
                        ) { meetings.show(section) }
                    }
                }
            }
            .padding(.top, 2)
            Spacer(minLength: Spacing.space2)
            if recording.current == nil, updates.showsLine, let offer = updates.offer,
                let text = UpdateText.line(updates.stage, offer: offer)
            {
                UpdateLine(updates: updates, offer: offer, text: text)
                    .padding(.bottom, 2)
            }
            EngineButton(engines: meetings.engines, navigation: navigation)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(.bgSidebar)
                .ignoresSafeArea()
        }
    }
}
