import SwiftUI

enum SidebarSection: CaseIterable, Hashable, Identifiable {
    case meetings
    case recentlyDeleted

    var id: Self { self }

    var title: String {
        switch self {
        case .meetings: localized("Meetings")
        case .recentlyDeleted: localized("Recently Deleted")
        }
    }

    var icon: ImageResource {
        switch self {
        case .meetings: .list
        case .recentlyDeleted: .trash
        }
    }
}
