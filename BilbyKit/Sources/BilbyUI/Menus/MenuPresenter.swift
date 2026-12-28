import AppKit
import Observation
import SwiftUI

@MainActor
protocol AnchoredPresenter: AnyObject {
    var anchor: NSView? { get set }
    func close()
}

@MainActor
@Observable
final class MenuPresenter: AnchoredPresenter {
    private(set) var isOpen = false
    @ObservationIgnored weak var anchor: NSView?
    @ObservationIgnored private var session: MenuSession?

    func open(
        _ entries: [MenuEntry], label: String, placement: MenuPlacement, whileTyping: Bool = false,
        showsIconSlot: Bool = true, isOnStage: Bool = false
    ) {
        guard session == nil, let anchor, anchor.window != nil else { return }
        let session = MenuSession(
            entries: entries, label: label, placement: placement, anchor: anchor, whileTyping: whileTyping,
            showsIconSlot: showsIconSlot, isOnStage: isOnStage
        ) { [weak self] in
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
final class MenuSession {
    private let panel: MenuPanel
    private let list: MenuListView
    private let entries: [MenuEntry]
    private let navigator: MenuNavigator
    private let placement: MenuPlacement
    private let whileTyping: Bool
    private let showsIconSlot: Bool
    private weak var anchor: NSView?
    private weak var parent: NSWindow?
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []
    private var ended: (() -> Void)?

    init(
        entries: [MenuEntry], label: String, placement: MenuPlacement, anchor: NSView, whileTyping: Bool,
        showsIconSlot: Bool, isOnStage: Bool, ended: @escaping () -> Void
    ) {
        self.entries = entries
        self.placement = placement
        self.whileTyping = whileTyping
        self.showsIconSlot = showsIconSlot
        self.anchor = anchor
        self.ended = ended
        parent = anchor.window
        navigator = MenuNavigator(entries)
        list = MenuListView(entries: entries, label: label, navigator: navigator, showsIconSlot: showsIconSlot)
        panel = MenuPanel(list: list, label: label, takesKeyboard: !whileTyping, isOnStage: isOnStage)
    }

    func begin() {
        guard let anchor, let parent, let screen = parent.screen ?? NSScreen.main else {
            end()
            return
        }
        let anchorFrame = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let frame = placement.frame(
            anchor: anchorFrame, contentHeight: MenuLayout(entries).height,
            contentWidth: placement.fitsContent
                ? MenuListView.idealWidth(of: entries, showsIconSlot: showsIconSlot) : 0, screen: screen.visibleFrame)
        list.choose = { [weak self] index in self?.choose(index) }
        panel.appearance = parent.effectiveAppearance
        panel.show(at: frame)
        parent.addChildWindow(panel, ordered: .above)
        if !whileTyping { panel.makeKey() }
        list.followsHighlightWithFocus = !whileTyping
        list.highlight(navigator.initial)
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

    private func choose(_ index: Int) {
        guard let item = entries[index].item, item.isEnabled else { return }
        end()
        item.perform()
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
        observe(NSWindow.didResignKeyNotification, of: whileTyping ? parent : panel)
    }

    private func observe(_ name: Notification.Name, of object: AnyObject?) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end() }
            })
    }

    private func consumes(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown: consumesKey(event)
        case .scrollWheel: event.window !== panel
        default: consumesClick(event)
        }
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
        if whileTyping, (parent?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        guard
            let command = MenuCommand(
                characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
                whileTyping: whileTyping)
        else {
            let isShortcut = event.modifierFlags.contains(.command)
            if isShortcut || whileTyping { end() }
            return !isShortcut && !whileTyping
        }
        switch command {
        case .choose:
            if let index = list.highlighted { choose(index) }
        case .dismiss:
            end()
        case .leave:
            let parent = parent
            end()
            guard !whileTyping else { return false }
            parent.map { Self.resend(event, to: $0) }
        default:
            list.highlight(navigator.destination(of: command, from: list.highlighted))
        }
        return true
    }

    private static func resend(_ event: NSEvent, to window: NSWindow) {
        let copy = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
            windowNumber: window.windowNumber, context: nil, characters: event.characters ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "", isARepeat: false,
            keyCode: event.keyCode)
        if let copy { NSApp.postEvent(copy, atStart: true) }
    }
}

struct MenuAnchor: NSViewRepresentable {
    let presenter: any AnchoredPresenter

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        presenter.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        presenter.anchor = view
    }
}

private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension View {
    func menuAnchor(_ presenter: any AnchoredPresenter) -> some View {
        background(MenuAnchor(presenter: presenter).accessibilityHidden(true))
            .onDisappear { presenter.close() }
    }
}
