import Foundation

enum EarLevel: Equatable {
    case absent
    case silent
    case low
    case medium
    case high

    init(_ level: Double?) {
        guard let level = EarMotion.normalized(level) else {
            self = .absent
            return
        }
        switch level {
        case 0: self = .silent
        case ..<0.34: self = .low
        case ..<0.67: self = .medium
        default: self = .high
        }
    }

    var name: String {
        switch self {
        case .absent: String(localized: "source missing", bundle: .module)
        case .silent: String(localized: "silent", bundle: .module)
        case .low: String(localized: "low level", bundle: .module)
        case .medium: String(localized: "medium level", bundle: .module)
        case .high: String(localized: "high level", bundle: .module)
        }
    }
}
