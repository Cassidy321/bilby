import SwiftUI

struct MenuItem {
    var title: String
    var spokenTitle: String?
    var icon: ImageResource?
    var isChecked = false
    var badge: (@MainActor () -> StatusBadge?)?
    var shortcut: String?
    var isEnabled = true
    var isDestructive = false
    var perform: @MainActor () -> Void

    var showsDanger: Bool { isDestructive && isEnabled }
}

enum MenuEntry {
    case header(String)
    case separator
    case item(MenuItem)

    var item: MenuItem? {
        if case .item(let item) = self { item } else { nil }
    }
}
