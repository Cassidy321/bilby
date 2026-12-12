import SwiftUI

enum SidebarSection: CaseIterable, Hashable, Identifiable {
    case meetings

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .meetings: "Meetings"
        }
    }

    var spokenTitle: String {
        switch self {
        case .meetings: localized("Meetings")
        }
    }

    var symbol: String {
        switch self {
        case .meetings: "list.bullet"
        }
    }

    var emptyTitle: LocalizedStringKey {
        switch self {
        case .meetings: "No meetings yet"
        }
    }

    var emptyMessage: LocalizedStringKey {
        switch self {
        case .meetings: "Your recorded calls and imported audio files show up here."
        }
    }
}
