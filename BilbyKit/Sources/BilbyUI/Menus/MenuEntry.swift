import SwiftUI

struct MenuItem {
    var title: String
    var spokenTitle: String?
    var icon: ImageResource?
    var isChecked = false
    var badge: (@MainActor () -> StatusBadge?)?
    var shortcut: String?
    var isEnabled = true
    var perform: @MainActor () -> Void
}

enum MenuEntry {
    case header(String)
    case separator
    case item(MenuItem)

    var item: MenuItem? {
        if case .item(let item) = self { item } else { nil }
    }
}
