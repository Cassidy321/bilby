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
                || Self.navigates(
                    characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
                    whileTyping: event.window?.firstResponder is NSTextView)
            : false
        if keyboard != isKeyboard { isKeyboard = keyboard }
    }

    nonisolated static func navigates(
        characters: String?, modifiers: NSEvent.ModifierFlags, whileTyping: Bool
    ) -> Bool {
        guard let scalar = characters?.unicodeScalars.first else { return false }
        if whileTyping { return [NSTabCharacter, NSBackTabCharacter].contains(Int(scalar.value)) }
        if modifiers.contains(.command) { return true }
        return [
            NSTabCharacter, NSBackTabCharacter, NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey,
            NSRightArrowFunctionKey, NSCarriageReturnCharacter, NSEnterCharacter, 0x1B, 0x20,
        ].contains(Int(scalar.value))
    }
}

extension NSEvent {
    var isCancel: Bool {
        charactersIgnoringModifiers == "\u{1b}" || modifierFlags.contains(.command) && characters == "."
    }
}

extension NSEvent? {
    var isSecondClick: Bool {
        guard let self, self.type == .leftMouseUp, self.clickCount > 1 else { return false }
        return ProcessInfo.processInfo.systemUptime - self.timestamp < NSEvent.doubleClickInterval
    }

    var isKeyRepeat: Bool {
        guard let self, self.type == .keyDown else { return false }
        return self.isARepeat
    }

    var isRepeated: Bool { isKeyRepeat || isSecondClick }
}

extension View {
    func focusRing(_ isFocused: Bool, radius: CGFloat, offset: CGFloat = 2) -> some View {
        modifier(FocusRing(isFocused: isFocused, radius: radius, offset: offset))
    }
}

private struct FocusRing: ViewModifier {
    let isFocused: Bool
    let radius: CGFloat
    let offset: CGFloat
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        content.overlay {
            if isFocused, activeState != .inactive, InputModality.shared.isKeyboard {
                RoundedRectangle(cornerRadius: radius + offset + 1)
                    .stroke(Color(.focus), lineWidth: 2)
                    .padding(-(offset + 1))
                    .allowsHitTesting(false)
            }
        }
    }
}
