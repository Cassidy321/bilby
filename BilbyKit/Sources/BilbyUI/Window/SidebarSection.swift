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

    var symbol: String {
        switch self {
        case .meetings: "list.bullet"
        case .recentlyDeleted: "trash"
        }
    }
}
