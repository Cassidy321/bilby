import Foundation

enum EarLevel: Equatable {
    case absent
    case low
    case medium
    case high

    init(_ level: Double) {
        guard level.isFinite else {
            self = .absent
            return
        }
        switch level {
        case ...0: self = .absent
        case ..<0.34: self = .low
        case ..<0.67: self = .medium
        default: self = .high
        }
    }

    var name: String {
        switch self {
        case .absent: String(localized: "no sound", bundle: .module)
        case .low: String(localized: "low level", bundle: .module)
        case .medium: String(localized: "medium level", bundle: .module)
        case .high: String(localized: "high level", bundle: .module)
        }
    }
}
