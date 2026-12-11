import AppKit
import BilbyEngines
import SwiftUI

struct EngineMenu: View {
    let engines: EnginesModel
    let navigation: AppNavigation
    @State private var anchor = MenuAnchor()

    var body: some View {
        Button(action: showMenu) {
            label
        }
        .buttonStyle(.plain)
        .background(MenuAnchorView(anchor: anchor))
        .accessibilityLabel(accessibilityLabel)
    }

    private var label: some View {
        HStack(spacing: Spacing.space2) {
            if let engine = engines.defaultEngine {
                let status = engines.status(of: engine)
                Group {
                    if status.symbol == nil {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(Color(.text3))
                    } else {
                        StatusSymbol(status: status)
                    }
                }
                .font(.system(size: 9))
                VStack(alignment: .leading, spacing: 0) {
                    Text(engine.name)
                        .font(.bilbyBody)
                        .foregroundStyle(Color(.text))
                    Text(engine.model)
                        .font(.bilbySmall)
                        .foregroundStyle(Color(.text2))
                }
                .lineLimit(1)
            } else {
                Text("No transcription engine", bundle: .module)
                    .font(.bilbyBody)
                    .foregroundStyle(Color(.text2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.bilbySmall)
                .foregroundStyle(Color(.text2))
        }
        .padding(.horizontal, Spacing.space2)
        .padding(.vertical, Spacing.space1)
        .contentShape(.rect)
    }

    private var accessibilityLabel: Text {
        guard let engine = engines.defaultEngine else {
            return Text("No transcription engine", bundle: .module)
        }
        return Text("Default engine: \(engine.name), \(engine.model)", bundle: .module)
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let actions = MenuActions()
        let menu = NSMenu()
        let list = engines.settings.engines
        if !list.isEmpty {
            menu.addItem(.sectionHeader(title: String(localized: "Default engine", bundle: .module)))
            for engine in list {
                let title =
                    engines.lacksTimes(engine)
                    ? String(localized: "\(engine.name)  ·  no times", bundle: .module) : engine.name
                let item = actions.item(title) { engines.makeDefault(engine) }
                item.state = engines.defaultEngine?.id == engine.id ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.addItem(actions.item(String(localized: "Add an Engine…", bundle: .module)) { navigation.addEngine() })
        if !list.isEmpty {
            menu.addItem(
                actions.item(String(localized: "Engine Settings…", bundle: .module)) {
                    navigation.openSettings(.engines)
                })
        }
        menu.addItem(.separator())
        menu.addItem(
            actions.item(String(localized: "Settings…", bundle: .module), key: ",") { navigation.openSettings() })
        let gap: CGFloat = 4
        let top = view.isFlipped ? -(menu.size.height + gap) : view.bounds.height + menu.size.height + gap
        withExtendedLifetime(actions) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: top), in: view)
        }
    }
}

@MainActor
private final class MenuActions: NSObject {
    private var handlers: [() -> Void] = []

    func item(_ title: String, key: String = "", handler: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: key)
        item.target = self
        item.tag = handlers.count
        handlers.append(handler)
        return item
    }

    @objc private func run(_ sender: NSMenuItem) {
        handlers[sender.tag]()
    }
}

@MainActor
final class MenuAnchor {
    weak var view: NSView?
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}
