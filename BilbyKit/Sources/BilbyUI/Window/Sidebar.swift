import SwiftUI

struct Sidebar: View {
    @Binding var selection: SidebarSection
    let engines: EnginesModel
    let navigation: AppNavigation

    var body: some View {
        VStack(spacing: 0) {
            SelectionList(
                label: localized("Sections"), ids: SidebarSection.allCases,
                selection: Binding {
                    selection
                } set: { section in
                    section.map { selection = $0 }
                },
                spoken: \.spokenTitle
            ) {
                VStack(spacing: 2) {
                    ForEach(SidebarSection.allCases) { section in
                        SectionRow(
                            title: section.title, symbol: section.symbol, isSelected: selection == section
                        ) { selection = section }
                    }
                }
            }
            .padding(.top, 2)
            Spacer(minLength: Spacing.space2)
            EngineButton(engines: engines, navigation: navigation)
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
