import SwiftUI

public enum EarsSize: Sendable {
    case recording
    case compact
    case inline

    var width: CGFloat {
        switch self {
        case .recording: 24
        case .compact: 12
        case .inline: 5
        }
    }

    var maxHeight: CGFloat {
        switch self {
        case .recording: 112
        case .compact: 56
        case .inline: 16
        }
    }

    var gap: CGFloat {
        switch self {
        case .recording: 12
        case .compact: 6
        case .inline: 3
        }
    }

    var flatHeight: CGFloat {
        switch self {
        case .recording: 10
        case .compact: 5
        case .inline: 3
        }
    }

    var flatColor: Color {
        switch self {
        case .recording, .compact: Color(.earFlat)
        case .inline: Color(.text2).opacity(0.6)
        }
    }
}
