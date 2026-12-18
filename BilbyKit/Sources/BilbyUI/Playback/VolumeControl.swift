import AppKit
import Observation
import SwiftUI

enum VolumeKey: Equatable {
    case raise
    case lower
    case silence
    case loudest
    case close
    case leave

    init?(characters: String?, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.isDisjoint(with: [.command, .control, .option]),
            let scalar = characters?.unicodeScalars.first
        else { return nil }
        switch Int(scalar.value) {
        case NSUpArrowFunctionKey, NSRightArrowFunctionKey: self = .raise
        case NSDownArrowFunctionKey, NSLeftArrowFunctionKey: self = .lower
        case NSHomeFunctionKey: self = .silence
        case NSEndFunctionKey: self = .loudest
        case NSCarriageReturnCharacter, NSEnterCharacter, 0x1B, 0x20: self = .close
        case NSTabCharacter, NSBackTabCharacter: self = .leave
        default: return nil
        }
    }
}

@MainActor
@Observable
final class VolumePresenter: AnchoredPresenter {
    private(set) var isOpen = false
    @ObservationIgnored weak var anchor: NSView?
    @ObservationIgnored private(set) var session: VolumeSession?

    func open(for playback: PlaybackModel) {
        guard session == nil, let anchor, anchor.window != nil else { return }
        let session = VolumeSession(playback: playback, anchor: anchor) { [weak self] in
            self?.session = nil
            self?.isOpen = false
        }
        self.session = session
        isOpen = true
        session.begin()
    }

    func close() {
        session?.end()
    }
}

@MainActor
final class VolumeSession {
    let panel: AnchoredPanel
    private let playback: PlaybackModel
    private weak var anchor: NSView?
    private weak var parent: NSWindow?
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []
    private var ended: (() -> Void)?
    private let post: (NSEvent) -> Void

    init(
        playback: PlaybackModel, anchor: NSView,
        post: @escaping (NSEvent) -> Void = { NSApp.postEvent($0, atStart: true) },
        ended: @escaping () -> Void
    ) {
        self.playback = playback
        self.post = post
        self.anchor = anchor
        self.ended = ended
        parent = anchor.window
        panel = VolumePanel(playback: playback)
    }

    func begin() {
        guard let anchor, let parent, let screen = parent.screen ?? NSScreen.main else {
            end()
            return
        }
        let anchorFrame = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let frame = MenuPlacement.volumeButton.frame(
            anchor: anchorFrame, contentHeight: PlayerSize.volumeBar.height,
            contentWidth: PlayerSize.volumeBar.width, screen: screen.visibleFrame)
        panel.appearance = parent.effectiveAppearance
        panel.show(at: frame)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        listen()
    }

    func end() {
        guard let ended else { return }
        self.ended = nil
        monitor.map(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
        let hadKeyboard = panel.isKeyWindow
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if hadKeyboard { parent?.makeKey() }
        ended()
    }

    func consumes(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown: consumesKey(event)
        case .scrollWheel: leaves(event)
        default: consumesClick(event)
        }
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            return consumes(event) ? nil : event
        }
        observe(NSApplication.didResignActiveNotification, of: NSApp)
        observe(NSWindow.willCloseNotification, of: parent)
        observe(NSWindow.didResizeNotification, of: parent)
        observe(NSWindow.didResignKeyNotification, of: panel)
    }

    private func observe(_ name: Notification.Name, of object: AnyObject?) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end() }
            })
    }

    private func leaves(_ event: NSEvent) -> Bool {
        if event.window !== panel { end() }
        return false
    }

    private func consumesClick(_ event: NSEvent) -> Bool {
        guard event.window !== panel else { return false }
        let onAnchor = anchor.map { anchor in
            event.window === anchor.window
                && anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
        }
        end()
        return onAnchor ?? false
    }

    private func consumesKey(_ event: NSEvent) -> Bool {
        guard let key = VolumeKey(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags)
        else {
            if event.modifierFlags.contains(.command) {
                end()
                return false
            }
            if !event.modifierFlags.isDisjoint(with: [.option, .control]) { hand(event) }
            return true
        }
        switch key {
        case .raise: playback.change(volumeBy: 1)
        case .lower: playback.change(volumeBy: -1)
        case .silence: playback.change(volume: 0)
        case .loudest: playback.change(volume: 1)
        case .close: end()
        case .leave: hand(event)
        }
        return true
    }

    private func hand(_ event: NSEvent) {
        let parent = parent
        end()
        if let parent, let copy = Self.copy(of: event, for: parent) { post(copy) }
    }

    private static func copy(of event: NSEvent, for window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
            windowNumber: window.windowNumber, context: nil, characters: event.characters ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "", isARepeat: false,
            keyCode: event.keyCode)
    }
}

final class VolumePanel: AnchoredPanel {
    init(playback: PlaybackModel) {
        super.init(label: localized("Volume"), takesKeyboard: true)
        let content = NSHostingView(rootView: VolumeBar(playback: playback))
        content.autoresizingMask = [.width, .height]
        let root = NSView()
        root.addSubview(content)
        contentView = root
    }
}

struct VolumeBar: View {
    let playback: PlaybackModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { area in
            let travel = max(0, area.size.height - PlayerSize.volumeInset * 2)
            let filled = travel * playback.volume
            let knob = PlayerSize.knob + 4
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color(.track).opacity(colorScheme == .light ? BarTrack.lightOpacity : 1))
                    .frame(width: PlayerSize.track, height: travel)
                Capsule()
                    .fill(Color(.saffron))
                    .overlay { Capsule().strokeBorder(Color(.accentBorder)) }
                    .frame(width: PlayerSize.track, height: filled)
                    .opacity(filled > 0 ? 1 : 0)
                Circle()
                    .fill(Color(.text))
                    .overlay { Circle().strokeBorder(Color(.bgPanel), lineWidth: 2) }
                    .frame(width: knob, height: knob)
                    .offset(y: knob / 2 - filled)
            }
            .padding(.vertical, PlayerSize.volumeInset)
            .frame(width: area.size.width, height: area.size.height)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    playback.change(
                        volume: Self.volume(at: drag.location.y - PlayerSize.volumeInset, travel: travel))
                })
        }
        .background { MenuBackground() }
        .accessibilityRepresentation {
            Slider(value: level, in: 0...1, step: PlaybackModel.volumeStep) {
                Text("Volume", bundle: .module)
            }
            .accessibilityValue(Wording.percent(playback.volume))
        }
    }

    private var level: Binding<Double> {
        Binding(get: { playback.volume }, set: { playback.change(volume: $0) })
    }

    nonisolated static func volume(at y: CGFloat, travel: CGFloat) -> Double {
        guard travel > 0 else { return 0 }
        return Double(min(max(1 - y / travel, 0), 1))
    }
}
