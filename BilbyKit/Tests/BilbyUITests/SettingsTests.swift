import AppKit
import BilbyEngines
import Foundation
import SwiftUI
import Testing

@testable import BilbyUI

struct EngineDraftTests {
    private let engine = Engine(
        name: "Voxtral mini", accountID: UUID(), model: "voxtral-mini-transcribe-3",
        parameters: [Parameter("diarize", "true")])

    @Test func editsAreTrimmedAndEmptyParametersAreLeftOut() {
        var draft = EngineDraft(engine)
        draft.name = " Voxtral "
        draft.parameters.append(ParameterDraft())
        draft.uploadLimit = 25_000_000
        let edited = draft.applied(to: engine)
        #expect(edited.name == "Voxtral")
        #expect(edited.parameters == [Parameter("diarize", "true")])
        #expect(edited.uploadLimit == 25_000_000)
    }

    @Test func anEmptyNameIsNotSavedButDoesNotBlockTheRest() {
        var draft = EngineDraft(engine)
        draft.name = "  "
        draft.model = "voxtral-small-transcribe-3"
        #expect(draft.lacksName)
        #expect(draft.applied(to: engine).name == "Voxtral mini")
        #expect(draft.applied(to: engine).model == "voxtral-small-transcribe-3")
    }

    @Test func aSavedEditLeavesTheTypingAlone() {
        var draft = EngineDraft(engine)
        draft.name = "Voxtral "
        draft.parameters.append(ParameterDraft())
        let typed = draft
        draft.follow(draft.applied(to: engine))
        #expect(draft == typed)
    }

    @Test func anEditThatCouldNotBeSavedIsTakenBack() {
        var draft = EngineDraft(engine)
        draft.name = "Renamed"
        draft.follow(engine)
        #expect(draft.name == "Voxtral mini")
        #expect(draft.applied(to: engine) == engine)
    }
}

struct AudioRouteTests {
    private func route(_ url: String, key: String? = nil, needsKey: Bool = false) -> AudioRoute {
        let account = Account(name: "A", baseURL: URL(string: url) ?? URL(filePath: "/"))
        return AudioRoute(account: account, keyEnding: key, needsKey: needsKey)
    }

    @Test(arguments: [
        ("https://api.mistral.ai/v1", AudioRoute.Destination.secure), ("https://192.168.1.40/v1", .secure),
        ("http://localhost:8000/v1", .thisMac), ("http://127.0.0.1:8000/v1", .thisMac),
        ("http://192.168.1.40:8000/v1", .network), ("http://10.0.0.2/v1", .network), ("http://172.20.0.2/v1", .network),
        ("http://studio.local:8000/v1", .network), ("http://studio:8000/v1", .network),
        ("http://169.254.3.4/v1", .network), ("http://[fe80::1]:8000/v1", .network), ("http://[fd12::1]/v1", .network),
        ("http://[::1]:8000/v1", .thisMac),
        ("http://172.40.0.2/v1", .open), ("http://api.example.com/v1", .open),
        ("http://10.1.2.3.example.com/v1", .open), ("http://192.168.1.40.example.net/v1", .open),
        ("http://10.1.2.999/v1", .open), ("http://[2001:db8::1]/v1", .open),
    ])
    func destinations(url: String, expected: AudioRoute.Destination) {
        #expect(route(url).destination == expected)
    }

    @Test func voiceOverHearsTheEndOfTheKeyNotTheDots() {
        let route = route("https://api.mistral.ai/v1", key: "7Q2d", needsKey: true)
        #expect(route.sentence.contains("•••• 7Q2d"))
        #expect(!route.spoken.contains("•"))
        #expect(route.spoken.contains("7Q2d"))
    }

    @Test func aKeyThatWouldTravelInClearIsNotAnnounced() {
        #expect(route("http://192.168.1.40:8000/v1", key: "7Q2d").key == .none)
        #expect(route("https://api.groq.com/openai/v1", needsKey: true).key == .missing)
    }
}

@MainActor
struct NavigationTests {
    @Test func cancellingAnEngineAddedFromTheWindowClosesTheSettingsToo() {
        let navigation = AppNavigation()
        navigation.addEngine()
        #expect(navigation.settings == .engines)
        #expect(navigation.dialog == .addEngine)
        navigation.cancelDialog()
        #expect(navigation.settings == nil)
        #expect(navigation.dialog == nil)
    }

    @Test func cancellingAnEngineAddedFromTheSettingsKeepsThemOpen() {
        let navigation = AppNavigation()
        navigation.openSettings(.general)
        navigation.addEngine()
        navigation.cancelDialog()
        #expect(navigation.settings == .engines)
    }

    @Test func anAddedEngineStaysInTheSettings() {
        let navigation = AppNavigation()
        navigation.addEngine()
        navigation.finishDialog()
        #expect(navigation.settings == .engines)
        #expect(navigation.dialog == nil)
        navigation.addEngine()
        navigation.cancelDialog()
        #expect(navigation.settings == .engines)
    }

    @Test func shortcutsDoNothingUnderADialog() {
        let navigation = AppNavigation()
        navigation.openSettings(.engines)
        navigation.open(.changeKey(UUID()))
        navigation.openSettings(.general)
        navigation.addEngine()
        #expect(navigation.settings == .engines)
        #expect(navigation.dialog != .addEngine)
    }

    @Test func settingsReopenOnTheFirstTab() {
        let navigation = AppNavigation()
        navigation.openSettings(.engines)
        navigation.openSettings()
        #expect(navigation.settings == .engines)
        navigation.closeSettings()
        navigation.openSettings()
        #expect(navigation.settings == .general)
    }
}

struct SelectionMoveTests {
    @Test func arrowsMoveAndStopAtTheEnds() {
        #expect(SelectionMove.neighbor(of: 1, in: [1, 2, 3], direction: .down) == 2)
        #expect(SelectionMove.neighbor(of: 2, in: [1, 2, 3], direction: .up) == 1)
        #expect(SelectionMove.neighbor(of: 1, in: [1, 2, 3], direction: .up) == nil)
        #expect(SelectionMove.neighbor(of: 3, in: [1, 2, 3], direction: .down) == nil)
        #expect(SelectionMove.neighbor(of: 2, in: [1, 2, 3], direction: .left) == nil)
    }

    @Test func arrowsStartFromAnEndWithoutSelection() {
        #expect(SelectionMove.neighbor(of: Int?.none, in: [1, 2, 3], direction: .down) == 1)
        #expect(SelectionMove.neighbor(of: 9, in: [1, 2, 3], direction: .up) == 3)
        #expect(SelectionMove.neighbor(of: Int?.none, in: [Int](), direction: .down) == nil)
    }
}

struct InputModalityTests {
    private func navigates(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], whileTyping: Bool = false
    ) -> Bool {
        InputModality.navigates(characters: characters, modifiers: modifiers, whileTyping: whileTyping)
    }

    @Test func onlyNavigationKeysShowTheFocusRing() {
        #expect(navigates("\t"))
        #expect(navigates("\u{F701}", .function))
        #expect(navigates("2", .command))
        #expect(!navigates("a"))
        #expect(!navigates("A", .shift))
    }

    @Test func typingInAFieldDoesNotShowTheFocusRing() {
        #expect(!navigates(" ", whileTyping: true))
        #expect(!navigates("\u{F702}", .function, whileTyping: true))
        #expect(!navigates("v", .command, whileTyping: true))
        #expect(navigates("\t", whileTyping: true))
    }
}

struct SecondClickTests {
    private func click(_ type: NSEvent.EventType = .leftMouseUp, count: Int, secondsAgo: TimeInterval = 0) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime - secondsAgo, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: count, pressure: 1)
    }

    @Test func onlyTheSecondClickOfADoubleClickIsIgnored() {
        #expect(click(count: 2).isSecondClick)
        #expect(!click(count: 1).isSecondClick)
        let nothing: NSEvent? = nil
        #expect(!nothing.isSecondClick)
    }

    @Test func anOldDoubleClickDoesNotBlockAPressFromVoiceOver() {
        #expect(!click(count: 2, secondsAgo: 60).isSecondClick)
    }
}
