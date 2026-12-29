import AppKit
import SwiftUI
import Testing

@testable import BilbyUI

@MainActor
struct MenuTests {
    private final class Updates: NSObject, NSMenuDelegate {
        private(set) var menus: [String] = []

        func menuNeedsUpdate(_ menu: NSMenu) {
            menus.append(menu.title)
        }
    }

    @Test func refreshingTheShortcutsUpdatesEveryMenu() {
        let updates = Updates()
        let bar = NSMenu()
        for title in ["File", "Meeting"] {
            let menu = NSMenu(title: title)
            menu.delegate = updates
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }

        MainMenu.refreshShortcuts(of: bar)

        #expect(updates.menus == ["File", "Meeting"])
    }

    private let entries: [MenuEntry] = [
        .header("Default engine"),
        Self.item("Voxtral mini"),
        Self.item("Voxtral small", isChecked: true),
        Self.item("Écoute maison", isEnabled: false),
        .separator,
        Self.item("Ajouter un moteur…"),
        Self.item("Réglages…"),
    ]

    private static func item(
        _ title: String, isChecked: Bool = false, isEnabled: Bool = true, perform: @escaping @MainActor () -> Void = {}
    ) -> MenuEntry {
        .item(MenuItem(title: title, isChecked: isChecked, isEnabled: isEnabled, perform: perform))
    }

    @Test func opensOnTheCheckedItemOrTheFirstOne() {
        #expect(MenuNavigator(entries).initial == 2)
        #expect(MenuNavigator([.header("A"), Self.item("B")]).initial == 1)
        #expect(MenuNavigator([.separator]).initial == nil)
        #expect(MenuNavigator([Self.item("Off", isChecked: true, isEnabled: false), Self.item("On")]).initial == 1)
    }

    @Test(arguments: [
        (MenuCommand.next, 1, 2), (.next, 2, 5), (.next, 5, 6), (.next, 6, 1),
        (.previous, 2, 1), (.previous, 5, 2), (.previous, 1, 6),
        (.first, 6, 1), (.last, 1, 6),
    ])
    func arrowsSkipHeadersSeparatorsAndDisabledItems(command: MenuCommand, from: Int, to: Int) {
        #expect(MenuNavigator(entries).destination(of: command, from: from) == to)
    }

    @Test func arrowsStartFromAnEndWithoutHighlight() {
        #expect(MenuNavigator(entries).destination(of: .next, from: nil) == 1)
        #expect(MenuNavigator(entries).destination(of: .previous, from: nil) == 6)
    }

    @Test(arguments: [("v", 2, 1), ("V", 1, 2), ("a", 1, 5), ("r", 1, 6), ("R", 6, 6), ("e", 2, 2), ("z", 2, 2)])
    func aLetterJumpsToTheNextReachableMatch(letter: String, from: Int, to: Int) {
        #expect(MenuNavigator(entries).destination(of: .jump(to: letter), from: from) == to)
    }

    @Test func aLetterIgnoresAccents() {
        let menu = [Self.item("Voxtral"), Self.item("Écoute")]
        #expect(MenuNavigator(menu).destination(of: .jump(to: "e"), from: 0) == 1)
    }

    @Test(arguments: [
        ("\u{F701}", MenuCommand.next), ("\u{F700}", .previous), ("\u{F729}", .first), ("\u{F72B}", .last),
        ("\r", .choose), ("\u{3}", .choose), (" ", .choose), ("\u{1B}", .dismiss), ("\t", .leave), ("\u{19}", .leave),
        ("g", .jump(to: "g")), ("2", .jump(to: "2")),
    ])
    func keysOfAMenu(characters: String, expected: MenuCommand) {
        #expect(MenuCommand(characters: characters, modifiers: .function, whileTyping: false) == expected)
    }

    @Test(arguments: [" ", "g", "\u{F729}", "\u{F72B}", "\u{7F}"])
    func keysLeftToTheFieldWhileTyping(characters: String) {
        #expect(MenuCommand(characters: characters, modifiers: [], whileTyping: true) == nil)
    }

    @Test func shortcutsAreNotMenuCommands() {
        #expect(MenuCommand(characters: ",", modifiers: .command, whileTyping: false) == nil)
        #expect(MenuCommand(characters: "t", modifiers: .command, whileTyping: false) == nil)
    }

    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func theEngineMenuOpensAboveAndKeepsTheWidthOfItsButton() {
        let button = CGRect(x: 110, y: 60, width: 200, height: 34)
        let frame = MenuPlacement.engineButton.frame(anchor: button, contentHeight: 250, screen: screen)
        #expect(frame == CGRect(x: 110, y: 100, width: 200, height: 250))
    }

    @Test func aFieldListOpensBelowAndIsNeverNarrowerThanItsContentNeeds() {
        let field = CGRect(x: 500, y: 500, width: 160, height: 26)
        let frame = MenuPlacement.field.frame(anchor: field, contentHeight: 64, screen: screen)
        #expect(frame == CGRect(x: 500, y: 432, width: 180, height: 64))
    }

    @Test func aMenuFlipsWhenItsSideIsTooShort() {
        let low = CGRect(x: 500, y: 40, width: 280, height: 26)
        #expect(MenuPlacement.field.frame(anchor: low, contentHeight: 118, screen: screen).minY == 70)
        let high = CGRect(x: 10, y: 850, width: 200, height: 34)
        #expect(MenuPlacement.engineButton.frame(anchor: high, contentHeight: 250, screen: screen).maxY == 844)
    }

    @Test(arguments: [(true, true, true), (true, false, false), (false, true, false), (false, false, false)])
    func onlyAnItemThatDeletesAndCanBeChosenShowsDanger(isDestructive: Bool, isEnabled: Bool, showsDanger: Bool) {
        let item = MenuItem(title: "A", isEnabled: isEnabled, isDestructive: isDestructive) {}
        #expect(item.showsDanger == showsDanger)
    }

    @Test func aMenuNeverLeavesTheScreen() {
        let right = CGRect(x: 1400, y: 500, width: 120, height: 26)
        #expect(MenuPlacement.field.frame(anchor: right, contentHeight: 64, screen: screen).maxX == 1440)
        let middle = CGRect(x: 100, y: 440, width: 280, height: 26)
        let tall = MenuPlacement.field.frame(anchor: middle, contentHeight: 2000, screen: screen)
        #expect(screen.contains(tall))
        #expect(tall.height == 436)
    }

    private struct Row {
        let title: String
        let icon: ImageResource
        var shortcut: String?

        @MainActor var entry: MenuEntry { .item(MenuItem(title: title, icon: icon, shortcut: shortcut) {}) }

        @MainActor var neededWidth: CGFloat {
            let margins: CGFloat = MenuLayout.padding * 2 + 8 * 2
            let slot: CGFloat = IconSize.slot + 6
            let label = margins + slot + width(of: title, fontSize: 13)
            guard let shortcut else { return label }
            let gap: CGFloat = 6 + Spacing.space3
            return label + gap + width(of: shortcut, fontSize: 11.5)
        }

        private func width(of text: String, fontSize: CGFloat) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width
        }
    }

    @Test func theActionsMenuIsAsWideAsItsLongestRowInEveryLanguage() throws {
        let path = try #require(Bundle.module.path(forResource: "fr", ofType: "lproj"))
        let french = try #require(Bundle(path: path))
        let translations: [(String) -> String] = [
            { $0 }, { french.localizedString(forKey: $0, value: nil, table: nil) },
        ]
        for translate in translations {
            let rows = [
                Row(title: translate("Rename"), icon: .pencil),
                Row(title: translate("Transcribe Again"), icon: .retry),
                Row(title: translate("Show in Finder"), icon: .folder, shortcut: "⇧⌘R"),
                Row(title: translate("Delete"), icon: .trash, shortcut: "⌘⌫"),
            ]
            let entries = rows.map(\.entry)
            let needed = rows.map(\.neededWidth).max() ?? 0
            let width = MenuListView.idealWidth(of: entries)
            let button = CGRect(x: 900, y: 500, width: 26, height: 22)
            let frame = MenuPlacement.actionsButton.frame(
                anchor: button, contentHeight: MenuLayout(entries).height, contentWidth: width, screen: screen)

            #expect(width >= needed.rounded(.down))
            #expect(width <= needed + 2)
            #expect(frame.width == width)
            #expect(frame.maxX == button.maxX)
        }
    }

    @Test func layoutAndHitTestingAgree() {
        let layout = MenuLayout(entries)
        #expect(layout.height == 181)
        #expect(layout.index(at: 2) == nil)
        for index in entries.indices {
            #expect(layout.index(at: layout.frame(of: index, width: 200).midY) == index)
        }
    }

    @Test func accessibilityNamesEveryItemItsStateAndTheHighlight() throws {
        var chosen: [Int] = []
        let list = MenuListView(entries: entries, label: "Engines", navigator: MenuNavigator(entries))
        list.choose = { chosen.append($0) }
        list.resize(toWidth: 200)
        list.highlight(2)

        #expect(list.accessibilityRole() == .menu)
        #expect(list.accessibilityLabel() == "Engines")
        let children = try #require(list.accessibilityChildren() as? [MenuTarget])
        #expect(children.map { $0.accessibilityRole() } == [.staticText] + Array(repeating: .menuItem, count: 5))
        #expect(children[1].accessibilityLabel() == "Voxtral mini")
        #expect(children[2].accessibilityLabel() == "Voxtral small, \(localized("selected"))")
        #expect(children.map { $0.isAccessibilityEnabled() }[3] == false)
        #expect(children[2].isAccessibilitySelected())

        list.highlight(1)
        #expect(!children[2].isAccessibilitySelected())
        #expect(children[1].accessibilityPerformPress())
        #expect(!children[3].accessibilityPerformPress())
        #expect(chosen == [1])
    }

    @Test func theKeyboardFocusFollowsTheHighlight() {
        let list = MenuListView(entries: entries, label: "Engines", navigator: MenuNavigator(entries))
        let panel = MenuPanel(list: list, label: "Engines", takesKeyboard: true)
        list.resize(toWidth: 200)
        list.highlight(2)
        #expect((panel.firstResponder as? MenuTarget)?.spoken.hasPrefix("Voxtral small") == true)
        list.highlight(5)
        #expect((panel.firstResponder as? MenuTarget)?.spoken == "Ajouter un moteur…")
    }

    @Test func pickingTheCurrentOptionAgainChangesNothing() {
        var selection = "mistral"
        var writes = 0
        let binding = Binding {
            selection
        } set: {
            selection = $0
            writes += 1
        }
        let options = [
            SelectOption(value: "mistral", title: "Mistral"),
            SelectOption(value: "groq", title: "Groq", startsSection: true),
        ]
        let entries = SelectOption.entries(options, selection: binding)
        #expect(entries.count == 3)

        entries[0].item?.perform()
        #expect(writes == 0)
        entries[2].item?.perform()
        #expect(writes == 1)
        #expect(selection == "groq")
    }
}
