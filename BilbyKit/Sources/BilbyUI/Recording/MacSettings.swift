import AppKit

enum MacSettings {
    case microphone
    case callAudio
    case notifications
    case storage

    private var pane: String {
        switch self {
        case .microphone: "com.apple.preference.security?Privacy_Microphone"
        case .callAudio: "com.apple.preference.security?Privacy_AudioCapture"
        case .notifications: "com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
        case .storage: "com.apple.settings.Storage"
        }
    }

    @MainActor
    func open() {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }
}
