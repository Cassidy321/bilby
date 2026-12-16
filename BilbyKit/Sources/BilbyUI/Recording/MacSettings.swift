import AppKit

enum MacSettings {
    case microphone
    case notifications

    private var pane: String {
        switch self {
        case .microphone: "com.apple.preference.security?Privacy_Microphone"
        case .notifications: "com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
        }
    }

    @MainActor
    func open() {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }
}
