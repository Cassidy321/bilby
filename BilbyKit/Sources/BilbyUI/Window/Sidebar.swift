import SwiftUI

struct Sidebar: View {
    @Binding var selection: SidebarSection
    let engines: EnginesModel
    let navigation: AppNavigation

    var body: some View {
        List(selection: $selection) {
            ForEach(SidebarSection.allCases) { section in
                Label {
                    Text(section.title, bundle: .module)
                } icon: {
                    Image(systemName: section.symbol)
                        .foregroundStyle(Color(.text2))
                }
                .tag(section)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            EngineMenu(engines: engines, navigation: navigation)
                .padding(.horizontal, Spacing.space2)
                .padding(.bottom, Spacing.space3)
        }
    }
}
