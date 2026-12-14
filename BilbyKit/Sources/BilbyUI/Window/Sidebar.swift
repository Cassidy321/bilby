import SwiftUI

struct Sidebar: View {
    let meetings: MeetingsModel
    let navigation: AppNavigation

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
