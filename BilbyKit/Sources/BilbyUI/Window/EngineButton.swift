import BilbyEngines
import SwiftUI

struct EngineButton: View {
    let engines: EnginesModel
    let navigation: AppNavigation
    @State private var menu = MenuPresenter()

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 9) {
                Image(systemName: "waveform")
                    .icon(IconSize.regular)
                    .foregroundStyle(Color(.text2))
                    .frame(width: IconSize.slot)
                Text(engines.defaultEngine?.name ?? localized("No engine"))
                    .textStyle(.strong)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge = status?.badge {
                    StatusIcon(badge: badge)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .icon(IconSize.chevron, weight: .medium)
                    .foregroundStyle(Color(.text3))
                    .frame(width: IconSize.small)
            }
        }
        .buttonStyle(EngineButtonStyle(isOpen: menu.isOpen))
        .menuAnchor(menu)
        .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
            showMenu()
            return .handled
        }
        .help(tooltip)
        .accessibilityLabel(spokenState)
        .accessibilityHint(Text("Opens a list of choices", bundle: .module))
    }

    private var status: EngineStatus? {
        engines.defaultEngine.map(engines.status)
    }

    private var tooltip: String {
        guard let engine = engines.defaultEngine, let status else { return "" }
        return "\(engine.name) · \(status.summary)"
    }

    private var spokenState: String {
        guard let engine = engines.defaultEngine, let status else { return localized("No engine") }
        return localized("Default engine: \(engine.name), \(status.summary)")
    }

    private func showMenu() {
        menu.open(
            EngineMenu.entries(engines: engines, navigation: navigation), label: menuLabel, placement: .engineButton)
    }

    private var menuLabel: String { localized("Transcription engines") }
}

@MainActor
enum EngineMenu {
    static func entries(engines: EnginesModel, navigation: AppNavigation) -> [MenuEntry] {
        let canEdit = !engines.settings.isReadOnly
        let list = engines.engines
        let choices = list.map { engine in
            let status = engines.status(of: engine)
            return MenuEntry.item(
                MenuItem(
                    title: engine.name,
                    spokenTitle: status.problem.map { "\(engine.name), \($0)" },
                    isChecked: engines.defaultEngine?.id == engine.id,
                    badge: { engines.status(of: engine).badge },
                    isEnabled: canEdit
                ) { engines.makeDefault(engine) })
        }
        var entries: [MenuEntry] = []
        if !choices.isEmpty {
            entries += [.header(localized("Default engine"))] + choices + [.separator]
        }
        entries.append(
            .item(
                MenuItem(title: localized("Add an Engine…"), symbol: "plus", isEnabled: canEdit) {
                    navigation.addEngine()
                }))
        if !choices.isEmpty {
            entries.append(
                .item(
                    MenuItem(title: localized("Manage Engines…"), symbol: "waveform") {
                        navigation.openSettings(.engines)
                    }))
        }
        return entries + [
            .separator,
            .item(
                MenuItem(title: localized("Settings…"), symbol: "slider.horizontal.3", shortcut: "⌘,") {
                    navigation.openSettings()
                }),
        ]
    }
}

private struct EngineButtonStyle: ButtonStyle {
    let isOpen: Bool

    func makeBody(configuration: Configuration) -> some View {
        Surface(isOpen: isOpen, configuration: configuration)
    }

    private struct Surface: View {
        let isOpen: Bool
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let fill = configuration.isPressed ? Color(.bgPress) : isHovered || isOpen ? Color(.bgHover) : .clear
            configuration.label
                .padding(.horizontal, 10)
                .frame(height: ControlHeight.engineButton)
                .background(fill, in: .rect(cornerRadius: Radius.row))
                .contentShape(.rect)
                .focusRing(isFocused, radius: Radius.row, offset: 0)
                .onHover { isHovered = $0 }
        }
    }
}
