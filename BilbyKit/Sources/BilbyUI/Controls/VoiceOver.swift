import AppKit
import BilbyEngines
import SwiftUI

@MainActor
enum VoiceOver {
    static func say(_ text: String) {
        say(text, priority: .high)
    }

    static func say(_ text: String, priority: NSAccessibilityPriorityLevel) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}

struct TestActivity: Equatable {
    let testing: Set<UUID>
    let results: [UUID: EngineTestResult]
}

extension EnginesModel {
    var testActivity: TestActivity { TestActivity(testing: testing, results: tests) }

    func announcements(since before: TestActivity) -> [String] {
        engines.filter { before.testing.contains($0.id) != testing.contains($0.id) }.map { engine in
            if testing.contains(engine.id) { return localized("Testing \(engine.name)") }
            if tests[engine.id] == before.results[engine.id] { return localized("Test of \(engine.name) cancelled") }
            return "\(engine.name), \(status(of: engine).summary)"
        }
    }
}

extension View {
    func announcesEngineChanges(_ engines: EnginesModel) -> some View {
        onChange(of: engines.testActivity) { before, _ in
            engines.announcements(since: before).forEach(VoiceOver.say)
        }
        .onChange(of: engines.defaultEngine?.id) { before, now in
            guard before != nil, now != nil, let engine = engines.defaultEngine else { return }
            VoiceOver.say(localized("Default engine: \(engine.name)"))
        }
    }
}
