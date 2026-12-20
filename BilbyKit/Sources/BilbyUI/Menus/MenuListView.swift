import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class MenuHighlight {
    var index: Int?
}

final class MenuListView: NSView {
    var choose: (Int) -> Void = { _ in }
    var followsHighlightWithFocus = true

    private let entries: [MenuEntry]
    private let layout: MenuLayout
    private let navigator: MenuNavigator
    private let state = MenuHighlight()
    private let drawing: NSHostingView<MenuRows>
    private var targets: [MenuTarget] = []

    init(entries: [MenuEntry], label: String, navigator: MenuNavigator, showsIconSlot: Bool = true) {
        self.entries = entries
        self.navigator = navigator
        layout = MenuLayout(entries)
        drawing = NSHostingView(
            rootView: MenuRows(entries: entries, highlight: state, showsIconSlot: showsIconSlot))
        super.init(frame: .zero)
        drawing.sizingOptions = []
        drawing.setAccessibilityHidden(true)
        addSubview(drawing)
        targets = entries.enumerated().map { index, entry in
            MenuTarget(entry) { [weak self] in self?.choose(index) }
        }
        targets.forEach(addSubview)
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel(label)
        setAccessibilityChildren(targets.filter { $0.isAccessibilityElement() })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var highlighted: Int? { state.index }

    static func idealWidth(of entries: [MenuEntry], showsIconSlot: Bool = true) -> CGFloat {
        let measure = NSHostingView(
            rootView: MenuRows(entries: entries, highlight: MenuHighlight(), showsIconSlot: showsIconSlot).fixedSize())
        return measure.fittingSize.width.rounded(.up)
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func resize(toWidth width: CGFloat) {
        setFrameSize(NSSize(width: width, height: layout.height))
        drawing.frame = bounds
        for (index, target) in targets.enumerated() {
            target.frame = layout.frame(of: index, width: width)
        }
    }

    func highlight(_ index: Int?) {
        guard index != state.index else { return }
        state.index.map { targets[$0].setAccessibilitySelected(false) }
        state.index = index
        guard let index else { return }
        let target = targets[index]
        target.setAccessibilitySelected(true)
        scrollToVisible(target.frame.insetBy(dx: 0, dy: -MenuLayout.padding))
        if followsHighlightWithFocus {
            window?.makeFirstResponder(target)
            NSAccessibility.post(element: target, notification: .focusedUIElementChanged)
        } else {
            VoiceOver.say(target.spoken)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let index = index(at: event), navigator.canReach(index) else { return }
        highlight(index)
    }

    override func mouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let index = index(at: event) else { return }
        choose(index)
    }

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return bounds.contains(point) ? layout.index(at: point.y) : nil
    }
}

final class MenuTarget: NSView {
    let spoken: String
    private let press: () -> Void

    init(_ entry: MenuEntry, press: @escaping () -> Void) {
        self.press = press
        spoken =
            switch entry {
            case .header(let title): title
            case .separator: ""
            case .item(let item):
                (item.spokenTitle ?? item.title) + (item.isChecked ? ", " + localized("selected") : "")
            }
        super.init(frame: .zero)
        switch entry {
        case .header(let title):
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityValue(title)
        case .separator:
            setAccessibilityElement(false)
        case .item(let item):
            setAccessibilityElement(true)
            setAccessibilityRole(.menuItem)
            setAccessibilityLabel(spoken)
            setAccessibilityEnabled(item.isEnabled)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityEnabled() else { return false }
        press()
        return true
    }
}

private struct MenuRows: View {
    let entries: [MenuEntry]
    let highlight: MenuHighlight
    let showsIconSlot: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                MenuRow(entry: entries[index], isActive: highlight.index == index, showsIconSlot: showsIconSlot)
            }
        }
        .padding(MenuLayout.padding)
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
    }
}

private struct MenuRow: View {
    let entry: MenuEntry
    let isActive: Bool
    let showsIconSlot: Bool

    var body: some View {
        Group {
            switch entry {
            case .header(let title):
                Text(title)
                    .textStyle(.smallStrong)
                    .foregroundStyle(Color(.text3))
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.space2)
                    .padding(.bottom, 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            case .separator:
                Rectangle()
                    .fill(Color(.separator))
                    .frame(height: 1)
                    .padding(.horizontal, 6)
            case .item(let item):
                label(item)
            }
        }
        .frame(height: MenuLayout.height(of: entry))
    }

    private func label(_ item: MenuItem) -> some View {
        HStack(spacing: 6) {
            if showsIconSlot { iconSlot(item) }
            Text(item.title)
                .textStyle(.body)
                .foregroundStyle(Color(.text))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let badge = item.badge?() {
                StatusIcon(badge: badge)
            } else if let shortcut = item.shortcut {
                Text(shortcut)
                    .textStyle(.small)
                    .foregroundStyle(isActive ? Color(.text2) : Color(.text3))
                    .padding(.leading, Spacing.space3)
            }
        }
        .padding(.horizontal, Spacing.space2)
        .frame(maxHeight: .infinity)
        .background(isActive ? Color(.bgPress) : .clear, in: .rect(cornerRadius: Radius.option))
        .opacity(item.isEnabled ? 1 : 0.4)
    }

    private func iconSlot(_ item: MenuItem) -> some View {
        ZStack {
            Color.clear
            if item.isChecked {
                Image(systemName: "checkmark")
                    .icon(IconSize.checkmark, weight: .semibold)
                    .foregroundStyle(Color(.text))
            } else if let symbol = item.symbol {
                Image(systemName: symbol)
                    .icon(IconSize.small)
                    .foregroundStyle(Color(.text2))
            }
        }
        .frame(width: IconSize.slot, height: IconSize.slot)
    }
}
