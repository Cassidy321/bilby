import AppKit
import SwiftUI

final class ReaderPanel: AnchoredPanel {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    let takesTyping: Bool
    var cancel: (() -> Void)?

    init(label: String, takesTyping: Bool) {
        self.takesTyping = takesTyping
        super.init(label: label, takesKeyboard: true)
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        let root = NSView()
        root.addSubview(host)
        contentView = root
    }

    func setContent(_ view: some View) {
        host.rootView = AnyView(view)
    }

    override func performClose(_ sender: Any?) {
        parent?.performClose(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        guard let cancel else { return super.cancelOperation(sender) }
        cancel()
    }

    var fittingHeight: CGFloat {
        host.frame.size.width = ReaderSize.panel
        return host.fittingSize.height
    }
}

@MainActor
final class PanelSession {
    private let panel: ReaderPanel
    private let anchor: CGRect
    private let floor: CGFloat
    private weak var parent: NSWindow?
    private let ended: (_ keeping: Bool, _ byKeyboard: Bool) -> Void
    private var hitsAnchor: (CGPoint) -> Bool = { _ in false }
    private var rightEdge = CGFloat.infinity
    private var monitor: Any?
    private var observers: [any NSObjectProtocol] = []
    private var isEnded = false

    var title: String {
        get { panel.title }
        set { panel.title = newValue }
    }

    init(
        label: String, takesTyping: Bool, anchor: CGRect, floor: CGFloat, parent: NSWindow,
        ended: @escaping (_ keeping: Bool, _ byKeyboard: Bool) -> Void
    ) {
        panel = ReaderPanel(label: label, takesTyping: takesTyping)
        self.anchor = anchor
        self.floor = floor
        self.parent = parent
        self.ended = ended
    }

    func setContent(_ view: some View) {
        panel.setContent(view)
    }

    func cancelOnEscape(keeping: Bool) {
        panel.cancel = { [weak self] in self?.end(keeping: keeping, byKeyboard: true) }
    }

    func closeOnClick(where hits: @escaping (CGPoint) -> Bool) {
        hitsAnchor = hits
    }

    func stay(leftOf edge: CGFloat) {
        rightEdge = edge
    }

    func begin() {
        guard let parent, let frame = place(panel.fittingHeight) else { return end(keeping: false) }
        panel.appearance = parent.effectiveAppearance
        panel.show(at: frame)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        listen()
    }

    private func place(_ height: CGFloat) -> CGRect? {
        guard let screen = parent?.screen ?? NSScreen.main else { return nil }
        var room = screen.visibleFrame
        let raised = min(max(room.minY, floor), anchor.minY)
        room.size.height -= raised - room.minY
        room.origin.y = raised
        if let parent {
            let window = parent.frame.insetBy(dx: Spacing.space2, dy: 0)
            let left = max(room.minX, window.minX)
            room.size.width = max(0, min(room.maxX, window.maxX, rightEdge) - left)
            room.origin.x = left
            let top = parent.convertToScreen(parent.contentLayoutRect).maxY
            room.size.height = max(0, min(room.maxY, top) - room.minY)
        }
        return MenuPlacement.readerPanel.frame(
            anchor: anchor, contentHeight: height, contentWidth: ReaderSize.panel, screen: room)
    }

    func end(keeping: Bool, byKeyboard: Bool = false) {
        guard !isEnded else { return }
        isEnded = true
        monitor.map(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
        let hadKeyboard = panel.isKeyWindow
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if hadKeyboard { parent?.makeKey() }
        ended(keeping, byKeyboard)
    }

    func fit(_ height: CGFloat) {
        guard !isEnded, abs(panel.frame.height - height) > 0.5, let frame = place(height) else { return }
        panel.setFrame(frame, display: true)
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]) { [weak self] event in
            guard let self else { return event }
            return handle(event)
        }
        observe(NSApplication.didResignActiveNotification, of: NSApp)
        observe(NSWindow.willCloseNotification, of: parent)
        observe(NSWindow.didResizeNotification, of: parent)
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard event.window !== panel else { return event }
        let isOnAnchor = event.type == .leftMouseDown && event.window === parent && hitsAnchor(event.locationInWindow)
        end(keeping: true)
        return isOnAnchor ? nil : event
    }

    private func observe(_ name: Notification.Name, of object: AnyObject?) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end(keeping: true) }
            })
    }
}

extension ReaderTextView {
    func panelAnchor(of range: NSRange) -> CGRect? {
        guard let window, let frame = frame(of: range) else { return nil }
        return window.convertToScreen(convert(frame, to: nil)).offsetBy(dx: -ReaderSize.panelShift, dy: 0)
    }

    func panelAnchor(of mark: NSRange, beside paragraph: NSRange) -> CGRect? {
        guard let window, let mark = frame(of: mark), let paragraph = frame(of: paragraph) else { return nil }
        let anchor = CGRect(x: mark.minX, y: paragraph.minY, width: mark.width, height: paragraph.height)
        return window.convertToScreen(convert(anchor, to: nil)).offsetBy(dx: -ReaderSize.panelShift, dy: 0)
    }

    var columnEdge: CGFloat? {
        guard let window, let width = textContainer?.size.width else { return nil }
        let edge = CGRect(x: textContainerOrigin.x + width + ReaderSize.panelShift, y: 0, width: 0, height: 0)
        return window.convertToScreen(convert(edge, to: nil)).minX
    }

    var panelFloor: CGFloat {
        guard let window, let scroll = enclosingScrollView else { return 0 }
        let clip = scroll.contentView
        let bottom = clip.convert(
            CGPoint(x: clip.bounds.minX, y: clip.bounds.maxY - scroll.contentInsets.bottom), to: nil)
        return window.convertToScreen(CGRect(origin: bottom, size: .zero)).minY
    }
}
