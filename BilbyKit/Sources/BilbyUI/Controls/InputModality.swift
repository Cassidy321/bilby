import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class InputModality {
    static let shared = InputModality()

    private(set) var isKeyboard = false

    private init() {
        _ = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            InputModality.shared.follow(event)
            return event
        }
    }

    private func follow(_ event: NSEvent) {
        let keyboard =
            event.type == .keyDown
            ? isKeyboard
                || Self.navigates(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags)
            : false
        if keyboard != isKeyboard { isKeyboard = keyboard }
    }

    nonisolated static func navigates(characters: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
        if modifiers.contains(.command) { return true }
        guard let scalar = characters?.unicodeScalars.first else { return false }
        return [
            NSTabCharacter, NSBackTabCharacter, NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey,
            NSRightArrowFunctionKey, NSCarriageReturnCharacter, NSEnterCharacter, 0x1B, 0x20,
        ].contains(Int(scalar.value))
    }
}

extension View {
    func focusRing(_ isFocused: Bool, radius: CGFloat, offset: CGFloat = 2) -> some View {
        overlay {
            if isFocused, InputModality.shared.isKeyboard {
                RoundedRectangle(cornerRadius: radius + offset + 1)
                    .stroke(Color(.focus), lineWidth: 2)
                    .padding(-(offset + 1))
                    .allowsHitTesting(false)
            }
        }
    }
}
