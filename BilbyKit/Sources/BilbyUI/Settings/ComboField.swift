import AppKit
import SwiftUI

struct ComboField: NSViewRepresentable {
    @Binding var text: String
    let suggestions: [String]
    var placeholder: String?
    let label: String

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.usesDataSource = false
        box.completes = true
        box.isButtonBordered = false
        box.delegate = context.coordinator
        box.setAccessibilityLabel(label)
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.text = $text
        if box.stringValue != text {
            box.stringValue = text
        }
        if (box.objectValues as? [String]) != suggestions {
            box.removeAllItems()
            box.addItems(withObjectValues: suggestions)
        }
        box.placeholderString = placeholder
        box.numberOfVisibleItems = max(1, min(suggestions.count, 8))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, NSComboBoxDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox else { return }
            text.wrappedValue = box.stringValue
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, box.indexOfSelectedItem >= 0,
                let value = box.itemObjectValue(at: box.indexOfSelectedItem) as? String
            else { return }
            text.wrappedValue = value
        }
    }
}
