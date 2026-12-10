import SwiftUI

enum SidebarSection: CaseIterable, Hashable, Identifiable {
    case meetings
    case openActions

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .meetings: "Meetings"
        case .openActions: "Open actions"
        }
    }

    var symbol: String {
        switch self {
        case .meetings: "list.bullet"
        case .openActions: "checkmark.square"
        }
    }

    var emptyTitle: LocalizedStringKey {
        switch self {
        case .meetings: "No meetings yet"
        case .openActions: "No open actions"
        }
    }

    var emptyMessage: LocalizedStringKey {
        switch self {
        case .meetings: "Your recorded calls and imported audio files show up here."
        case .openActions: "Actions from your meeting summaries show up here."
        }
    }
}
