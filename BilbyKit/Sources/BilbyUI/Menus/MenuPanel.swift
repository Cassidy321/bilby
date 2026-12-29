import AppKit
import SwiftUI

class AnchoredPanel: NSPanel {
    private let takesKeyboard: Bool

    init(label: String, takesKeyboard: Bool) {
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
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }

    func show(at frame: CGRect) {
        setFrame(frame, display: false)
        guard let content = contentView else { return }
        for view in content.subviews { view.frame = content.bounds }
        fitContent(to: frame)
        let fades = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = fades ? 0 : 1
        orderFront(nil)
        guard fades else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            animator().alphaValue = 1
        }
    }

    func fitContent(to frame: CGRect) {}
}

final class MenuPanel: AnchoredPanel {
    init(list: MenuListView, label: String, takesKeyboard: Bool, isOnStage: Bool = false) {
        super.init(label: label, takesKeyboard: takesKeyboard)
        if isOnStage { list.appearance = NSAppearance(named: .darkAqua) }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = list
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Radius.menu
        scroll.layer?.masksToBounds = true

        let background = NSHostingView(rootView: MenuBackground(isOnStage: isOnStage))
        let content = NSView()
        for view in [background, scroll] {
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        content.setAccessibilityChildren([scroll])
        contentView = content
    }

    override func fitContent(to frame: CGRect) {
        if let scroll = contentView?.subviews.last as? NSScrollView, let list = scroll.documentView as? MenuListView {
            list.resize(toWidth: frame.width)
        }
    }
}

struct MenuBackground: View {
    var radius = Radius.menu
    var isOnStage = false
    @Environment(\.colorScheme) private var colorScheme

    private var outline: ColorResource {
        if isOnStage { return .stageSeparator }
        return colorScheme == .dark ? .controlBorder : .separator
    }

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color(isOnStage ? .stageRaised : .bgPanel))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color(outline))
            }
    }
}
