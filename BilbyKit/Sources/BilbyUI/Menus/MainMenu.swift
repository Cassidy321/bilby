import AppKit

@MainActor
enum MainMenu {
    static func refreshShortcuts(of bar: NSMenu? = NSApp.mainMenu) {
        for menu in bar?.items.compactMap(\.submenu) ?? [] {
            menu.delegate?.menuNeedsUpdate?(menu)
        }
    }
}
