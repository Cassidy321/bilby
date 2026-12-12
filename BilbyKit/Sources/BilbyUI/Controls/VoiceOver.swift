import AppKit
import BilbyEngines
import SwiftUI

@MainActor
enum VoiceOver {
    static func say(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

extension View {
    func announcesEngineChanges(_ engines: EnginesModel) -> some View {
        onChange(of: engines.testing) { before, now in
            for engine in engines.engines where before.contains(engine.id) != now.contains(engine.id) {
                VoiceOver.say(
                    now.contains(engine.id)
                        ? localized("Testing \(engine.name)")
                        : "\(engine.name), \(engines.status(of: engine).summary)")
            }
        }
        .onChange(of: engines.defaultEngine?.id) { before, now in
            guard before != nil, now != nil, let engine = engines.defaultEngine else { return }
            VoiceOver.say(localized("Default engine: \(engine.name)"))
        }
    }
}
