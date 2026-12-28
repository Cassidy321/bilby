import Foundation

enum MeetingsSection {
    case meetings
    case recentlyDeleted

    var title: String {
        switch self {
        case .meetings: localized("Meetings")
        case .recentlyDeleted: localized("Recently Deleted")
        }
    }
}
