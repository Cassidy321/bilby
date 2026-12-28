import BilbyEngines
import SwiftUI

struct EngineButton: View {
    let engines: EnginesModel
    let navigation: AppNavigation
    @State private var menu = MenuPresenter()

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 9) {
                Icon(.waveform, side: IconSize.regular)
                    .foregroundStyle(Color(.text))
                    .frame(width: IconSize.tile, height: IconSize.tile)
                    .background(Color(.bgSelected), in: .rect(cornerRadius: Radius.control))
                Text(engines.defaultEngine?.name ?? localized("No engine"))
                    .textStyle(.strong)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge = status?.badge {
                    StatusIcon(badge: badge)
                }
                Icon(.chevronsUpDown, side: IconSize.chooser)
                    .foregroundStyle(Color(.text3))
            }
        }
        .buttonStyle(CardButtonStyle(isOpen: menu.isOpen))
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

private struct CardButtonStyle: ButtonStyle {
    let isOpen: Bool

    func makeBody(configuration: Configuration) -> some View {
        Surface(isOpen: isOpen, configuration: configuration)
    }

    private struct Surface: View {
        let isOpen: Bool
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isFocused) private var isFocused

        private var veil: Color {
            if configuration.isPressed { return Color(.bgPress) }
            return isHovered || isOpen ? Color(.bgHover) : .clear
        }

        var body: some View {
            configuration.label
                .padding(.leading, 7)
                .padding(.trailing, 10)
                .frame(height: ControlHeight.engineButton)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Radius.menu)
                    shape.fill(Color(.bgRaised))
                        .shadow(color: Color(.shadow), radius: 1, y: 1)
                    shape.fill(veil)
                    shape.strokeBorder(Color(.separator))
                }
                .contentShape(.rect)
                .pressableFocus(isFocused, radius: Radius.menu, offset: 0)
                .onHover { isHovered = $0 }
        }
    }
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
                MenuItem(title: localized("Add an Engine…"), icon: .plus, isEnabled: canEdit) {
                    navigation.addEngine()
                }))
        if !choices.isEmpty {
            entries.append(
                .item(
                    MenuItem(title: localized("Manage Engines…"), icon: .waveform) {
                        navigation.openSettings(.engines)
                    }))
        }
        return entries + [
            .separator,
            .item(
                MenuItem(title: localized("Settings…"), icon: .sliders, shortcut: "⌘,") {
                    navigation.openSettings()
                }),
        ]
    }
}
