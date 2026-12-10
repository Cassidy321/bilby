import SwiftUI

public struct MainWindow: View {
    @State private var section: SidebarSection = .meetings

    public init() {}

    public var body: some View {
        NavigationSplitView {
            Sidebar(selection: $section)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        } content: {
            EmptyColumn(title: section.emptyTitle, message: section.emptyMessage)
                .navigationTitle(Text(section.title, bundle: .module))
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 400)
        } detail: {
            Color(.bg)
                .frame(minWidth: 560)
                .accessibilityHidden(true)
        }
    }
}

#Preview {
    MainWindow()
        .frame(width: 1180, height: 720)
}
