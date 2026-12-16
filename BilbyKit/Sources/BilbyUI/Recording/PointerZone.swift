import AppKit
import SwiftUI

extension View {
    func followsPointer(_ isFollowed: Bool, _ report: @escaping (Bool) -> Void) -> some View {
        background {
            if isFollowed { PointerZone(report: report) }
        }
    }
}

private struct PointerZone: NSViewRepresentable {
    let report: (Bool) -> Void

    func makeNSView(context: Context) -> PointerView { PointerView(report: report) }

    func updateNSView(_ view: PointerView, context: Context) {
        view.report = report
    }

}

final class PointerView: NSView {
    var report: (Bool) -> Void
    private var isInside = false

    init(report: @escaping (Bool) -> Void) {
        self.report = report
        super.init(frame: .zero)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self))
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(letGo), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(
            self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseMoved(with event: NSEvent) { show(true) }

    override func mouseExited(with event: NSEvent) { show(false) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { show(false) }
    }

    func show(_ isInside: Bool) {
        guard isInside != self.isInside else { return }
        self.isInside = isInside
        report(isInside)
    }

    @objc private func letGo() { show(false) }

    @objc private func occlusionChanged(_ change: Notification) {
        guard let window, change.object as? NSWindow === window else { return }
        if !window.occlusionState.contains(.visible) { letGo() }
    }
}
