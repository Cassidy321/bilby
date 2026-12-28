import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class InputModality {
    static let shared = InputModality()

    private(set) var isKeyboard = false
    @ObservationIgnored private var focusedPressables: Set<UUID> = []

    var isOnPressable: Bool { isKeyboard && !focusedPressables.isEmpty }

    private init() {
        _ = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            InputModality.shared.follow(event)
            return event
        }
    }

    func setPressable(_ id: UUID, isFocused: Bool) {
        if isFocused { focusedPressables.insert(id) } else { focusedPressables.remove(id) }
    }

    func follow(_ event: NSEvent) {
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
            NSRightArrowFunctionKey, NSCarriageReturnCharacter, NSEnterCharacter, 0x1B,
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
}

extension View {
    func focusRing(
        _ isFocused: Bool, radius: CGFloat, offset: CGFloat = 2, color: ColorResource = .focus
    ) -> some View {
        modifier(FocusRing(isFocused: isFocused, radius: radius, offset: offset, color: color))
    }

    func pressableFocus(
        _ isFocused: Bool, radius: CGFloat, offset: CGFloat = 2, color: ColorResource = .focus
    ) -> some View {
        focusRing(isFocused, radius: radius, offset: offset, color: color)
            .modifier(PressableFocus(isFocused: isFocused))
    }
}

private struct PressableFocus: ViewModifier {
    let isFocused: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused) { InputModality.shared.setPressable(id, isFocused: isFocused) }
            .onDisappear { InputModality.shared.setPressable(id, isFocused: false) }
    }
}

private struct FocusRing: ViewModifier {
    let isFocused: Bool
    let radius: CGFloat
    let offset: CGFloat
    let color: ColorResource
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        content.overlay {
            if isFocused, activeState != .inactive, InputModality.shared.isKeyboard {
                RoundedRectangle(cornerRadius: radius + offset + 1)
                    .stroke(Color(color), lineWidth: 2)
                    .padding(-(offset + 1))
                    .allowsHitTesting(false)
            }
        }
    }
}
