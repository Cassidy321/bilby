import AppKit
import SwiftUI

final class MenuPanel: NSPanel {
    private let takesKeyboard: Bool

    init(list: MenuListView, label: String, takesKeyboard: Bool) {
        self.takesKeyboard = takesKeyboard
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = label
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = list
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Radius.menu
        scroll.layer?.masksToBounds = true

        let background = NSHostingView(rootView: MenuBackground())
        let content = NSView()
        for view in [background, scroll] {
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        content.setAccessibilityChildren([scroll])
        contentView = content
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }

    func show(at frame: CGRect) {
        setFrame(frame, display: false)
        guard let content = contentView else { return }
        for view in content.subviews { view.frame = content.bounds }
        if let scroll = content.subviews.last as? NSScrollView, let list = scroll.documentView as? MenuListView {
            list.resize(toWidth: frame.width)
        }
        let fades = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = fades ? 0 : 1
        orderFront(nil)
        guard fades else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            animator().alphaValue = 1
        }
    }
}

private struct MenuBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Radius.menu)
            .fill(Color(.bgPanel))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.menu)
                    .strokeBorder(Color(.separator))
            }
    }
}
