import SwiftUI

enum SoundLevel: Equatable {
    case absent
    case silent
    case low
    case medium
    case high

    init(_ level: Double?) {
        guard let level = Self.normalized(level) else {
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

    static func normalized(_ level: Double?) -> Double? {
        level.map { $0.isFinite ? min(max($0, 0), 1) : 0 }
    }

    static func spoken(voice: Double?, call: Double?, isInCall: Bool, isVoiceMuted: Bool) -> Text {
        let voiceName = isVoiceMuted ? localized("muted") : SoundLevel(voice).name
        let callName = SoundLevel(call).name
        return isInCall
            ? Text("your voice: \(voiceName), the call: \(callName)", bundle: .module)
            : Text("your voice: \(voiceName), Mac audio: \(callName)", bundle: .module)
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
