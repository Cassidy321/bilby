import AppKit
import SwiftUI

enum PlaybackCommand: CaseIterable {
    case toggle
    case back
    case forward
    case previousPassage
    case nextPassage

    var shortcut: KeyboardShortcut {
        switch self {
        case .toggle: KeyboardShortcut(.space, modifiers: [])
        case .back: KeyboardShortcut(.leftArrow, modifiers: .option)
        case .forward: KeyboardShortcut(.rightArrow, modifiers: .option)
        case .previousPassage: KeyboardShortcut(.upArrow, modifiers: .option)
        case .nextPassage: KeyboardShortcut(.downArrow, modifiers: .option)
        }
    }

    init?(characters: String?, modifiers: NSEvent.ModifierFlags) {
        let held = modifiers.intersection([.command, .control, .option, .shift])
        let command = Self.allCases.first { command in
            characters == String(command.shortcut.key.character)
                && held == (command.shortcut.modifiers == .option ? .option : [])
        }
        guard let command else { return nil }
        self = command
    }
}

@MainActor
final class PlaybackKeys {
    private let playback: PlaybackModel
    private let navigation: AppNavigation

    init(playback: PlaybackModel, navigation: AppNavigation) {
        self.playback = playback
        self.navigation = navigation
    }

    func consumes(_ event: NSEvent, sentTo target: NSWindow?, main window: NSWindow?) -> Bool {
        if Self.deletesText(event), target is ReaderPanel || (target?.firstResponder as? NSText)?.isEditable == true {
            target?.sendEvent(event)
            return true
        }
        guard
            let command = PlaybackCommand(
                characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags),
            let target
        else { return false }
        if let panel = target as? ReaderPanel {
            if !panel.takesTyping, let window, plays(command, in: window) {
                if command != .toggle || !event.isARepeat { playback.perform(command) }
            } else {
                panel.sendEvent(event)
            }
            return true
        }
        guard !Self.showsAPanel(target) else { return false }
        if target === window, plays(command, in: target) {
            if command != .toggle || !event.isARepeat { playback.perform(command) }
        } else {
            target.sendEvent(event)
        }
        return true
    }

    static func deletesText(_ event: NSEvent) -> Bool {
        let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first.map { Int($0.value) }
        return event.modifierFlags.contains(.command)
            && (scalar == NSBackspaceCharacter || scalar == NSDeleteCharacter || scalar == NSDeleteFunctionKey)
    }

    static func showsAList(_ window: NSWindow) -> Bool {
        window is MenuPanel || window.childWindows?.contains { $0 is MenuPanel } == true
    }

    static func showsAPanel(_ window: NSWindow) -> Bool {
        window is AnchoredPanel || window.childWindows?.contains { $0 is AnchoredPanel } == true
    }

    private func plays(_ command: PlaybackCommand, in window: NSWindow) -> Bool {
        guard playback.can(command), navigation.acceptsCommands else { return false }
        if (window.firstResponder as? NSText)?.isEditable == true { return false }
        guard command == .toggle else { return true }
        return !(window.firstResponder is NSButton) && !InputModality.shared.isOnPressable
    }
}

extension PlaybackModel {
    var speed: Binding<Double> {
        Binding(get: { self.rate }, set: { self.change(rate: $0) })
    }
}

extension View {
    func playbackSupport(_ playback: PlaybackModel, of meetings: MeetingsModel, navigation: AppNavigation) -> some View
    {
        background(PlaybackFollower(playback: playback, meetings: meetings))
            .background(KeyCatcher(playback: playback, navigation: navigation).accessibilityHidden(true))
    }
}

private struct PlaybackFollower: View {
    let playback: PlaybackModel
    let meetings: MeetingsModel

    var body: some View {
        Color.clear
            .onAppear { playback.open(meetings.playable) }
            .onChange(of: meetings.playable) { _, meeting in playback.open(meeting) }
            .onDisappear(perform: playback.close)
    }
}

private struct KeyCatcher: NSViewRepresentable {
    let playback: PlaybackModel
    let navigation: AppNavigation

    func makeNSView(context: Context) -> CatcherView {
        CatcherView(keys: PlaybackKeys(playback: playback, navigation: navigation))
    }

    func updateNSView(_ view: CatcherView, context: Context) {}

    final class CatcherView: NSView {
        private let keys: PlaybackKeys
        private var monitor: Any?

        init(keys: PlaybackKeys) {
            self.keys = keys
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return keys.consumes(event, sentTo: event.window, main: window) ? nil : event
            }
        }
    }
}
