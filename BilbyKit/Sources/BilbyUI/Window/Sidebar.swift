import SwiftUI

struct Sidebar: View {
    @Binding var selection: SidebarSection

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
            Text("No engine", bundle: .module)
                .font(.bilbyBody)
                .foregroundStyle(Color(.text2))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.space4)
        }
    }
}
