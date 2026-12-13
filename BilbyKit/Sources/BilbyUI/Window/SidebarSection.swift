import SwiftUI

enum SidebarSection: CaseIterable, Hashable, Identifiable {
    case meetings

    var id: Self { self }

    var title: String {
        switch self {
        case .meetings: localized("Meetings")
        }
    }

    var symbol: String {
        switch self {
        case .meetings: "list.bullet"
        }
    }
}
