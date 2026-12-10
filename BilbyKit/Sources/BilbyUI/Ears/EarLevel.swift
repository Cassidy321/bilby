import Foundation

enum EarLevel: Equatable {
    case absent
    case low
    case medium
    case high

    init(_ level: Double) {
        switch level {
        case ...0: self = .absent
        case ..<0.34: self = .low
        case ..<0.67: self = .medium
        default: self = .high
        }
    }

    var name: String {
        switch self {
        case .absent: String(localized: "absent", bundle: .module)
        case .low: String(localized: "low", bundle: .module)
        case .medium: String(localized: "medium", bundle: .module)
        case .high: String(localized: "high", bundle: .module)
        }
    }
}
