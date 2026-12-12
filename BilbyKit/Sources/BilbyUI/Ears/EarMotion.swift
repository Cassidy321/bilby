import SwiftUI

enum EarSide {
    case voice
    case call

    var outwardTilt: Angle {
        switch self {
        case .voice: .degrees(-9)
        case .call: .degrees(9)
        }
    }
}

enum EarMotion {
    private static let restFraction = 0.3

    static func normalized(_ level: Double?) -> Double? {
        level.map { $0.isFinite ? min(max($0, 0), 1) : 0 }
    }

    static func height(level: Double?, size: EarsSize) -> CGFloat {
        guard let level = normalized(level) else { return size.flatHeight }
        return size.maxHeight * (restFraction + (1 - restFraction) * level)
    }

    static func tilt(level: Double?, side: EarSide) -> Angle {
        level == nil ? .zero : side.outwardTilt
    }

    static func animation(from old: Double, to new: Double, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return new > old ? .linear(duration: 0.06) : .easeOut(duration: 0.25)
    }
}
