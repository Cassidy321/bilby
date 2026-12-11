import AppKit
import BilbyCore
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
        HStack(alignment: .firstTextBaseline, spacing: Spacing.space2) {
            Group {
                if let engine = engines.defaultEngine {
                    let status = engines.status(of: engine)
                    if status.symbol == nil {
                        Image(systemName: "circle")
                            .foregroundStyle(Color(.text3))
                    } else {
                        StatusSymbol(status: status)
                    }
                } else {
                    Image(systemName: "circle.dashed")
                        .foregroundStyle(Color(.text2))
                }
            }
            .font(.bilbySmall)
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                if let engine = engines.defaultEngine {
                    Text(engine.name)
                        .font(.bilbyBody)
                        .foregroundStyle(Color(.text))
                        .lineLimit(1)
                    engines.status(of: engine).summary
                        .font(.bilbySmall)
                        .foregroundStyle(Color(.text2))
                        .lineLimit(1)
                } else {
                    Text("No transcription engine", bundle: .module)
                        .font(.bilbyBody)
                        .foregroundStyle(Color(.text))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.bilbySmall)
                .foregroundStyle(Color(.text2))
        }
        .padding(.horizontal, Spacing.space2)
        .padding(.vertical, Spacing.space1)
        .contentShape(.rect)
        .help(engines.defaultEngine.map { Text(verbatim: "\($0.name) · \($0.model)") } ?? Text(verbatim: ""))
    }

    private var accessibilityLabel: Text {
        guard let engine = engines.defaultEngine else {
            return Text("No transcription engine", bundle: .module)
        }
        return Text("Default engine: \(engine.name), \(engines.status(of: engine).summary)", bundle: .module)
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let actions = MenuActions()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let readOnly = engines.settings.isReadOnly
        let list = engines.settings.engines
        if !list.isEmpty {
            menu.addItem(.sectionHeader(title: String(localized: "Default engine", bundle: .module)))
            for engine in list {
                let item = actions.item(engine.name) { engines.makeDefault(engine) }
                if let note = note(for: engine) {
                    item.attributedTitle = Self.title(engine.name, note: note)
                }
                item.state = engines.defaultEngine?.id == engine.id ? .on : .off
                item.isEnabled = !readOnly
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let add = actions.item(String(localized: "Add an Engine…", bundle: .module)) { navigation.addEngine() }
        add.isEnabled = !readOnly
        menu.addItem(add)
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

extension EngineMenu {
    private func note(for engine: Engine) -> String? {
        switch engines.status(of: engine) {
        case .warning: String(localized: "no times", bundle: .module)
        case .failure(let result):
            if case .failed(.unauthorized, let status) = result.outcome {
                String(localized: "key refused\(status.map { " (\($0))" } ?? "")", bundle: .module)
            } else {
                String(localized: "test failed", bundle: .module)
            }
        case .untested, .testing, .ok: nil
        }
    }

    private static func title(_ name: String, note: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 220)]
        let font = NSFont.menuFont(ofSize: 0)
        let title = NSMutableAttributedString(
            string: name, attributes: [.font: font, .paragraphStyle: paragraph])
        title.append(
            NSAttributedString(
                string: "\t" + note,
                attributes: [
                    .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
                ]))
        return title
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
