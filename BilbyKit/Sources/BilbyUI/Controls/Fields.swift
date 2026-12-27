import AppKit
import SwiftUI

func localized(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}

private func fieldPrompt(_ prompt: String?) -> Text {
    Text(verbatim: prompt ?? "").foregroundStyle(Color(.text3))
}

struct InputField: View {
    let label: String
    @Binding var text: String
    var prompt: String?
    var isSecret = false
    var problem: String?
    var width: CGFloat? = FieldWidth.regular
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if isSecret {
                    SecureField(text: $text, prompt: fieldPrompt(prompt)) { Text(label) }
                } else {
                    TextField(text: $text, prompt: fieldPrompt(prompt)) { Text(label) }
                }
            }
            .textFieldStyle(.plain)
            .labelsHidden()
            .focused($isFocused)
            .accessibilityLabel(label)
            .accessibilityHint(problem ?? "")
            .padding(.horizontal, 9)
            .fieldFrame(isFocused: isFocused, isInvalid: problem != nil)
            .frame(width: width)
            .onTapGesture { isFocused = true }
            FieldProblem(text: problem)
        }
    }
}

struct SuggestionField: View {
    let label: String
    let listLabel: String
    @Binding var text: String
    let suggestions: [String]
    var prompt: String?
    var problem: String?
    @State private var menu = MenuPresenter()
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField(text: $text, prompt: fieldPrompt(prompt)) { Text(label) }
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .focused($isFocused)
                    .accessibilityLabel(label)
                    .accessibilityHint(problem ?? "")
                    .onKeyPress(.downArrow) {
                        guard !suggestions.isEmpty, !menu.isOpen else { return .ignored }
                        showSuggestions()
                        return .handled
                    }
                if !suggestions.isEmpty {
                    Button(action: showSuggestions) {
                        Image(systemName: "chevron.down")
                            .icon(IconSize.chevron, weight: .semibold)
                    }
                    .buttonStyle(.bilbyIcon(width: 20, height: 20))
                    .focusable(false)
                    .accessibilityLabel(listLabel)
                    .padding(.trailing, -5)
                }
            }
            .padding(.horizontal, 9)
            .fieldFrame(isFocused: isFocused, isInvalid: problem != nil)
            .frame(width: FieldWidth.regular)
            .menuAnchor(menu)
            .onTapGesture { isFocused = true }
            FieldProblem(text: problem)
        }
    }

    private func showSuggestions() {
        isFocused = true
        menu.open(
            suggestions.map { suggestion in
                .item(MenuItem(title: suggestion, isChecked: suggestion == text) { text = suggestion })
            }, label: listLabel, placement: .field, whileTyping: true)
    }
}

private struct FieldProblem: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .textStyle(.small)
                .foregroundStyle(Color(.dangerInk))
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { VoiceOver.say(text) }
        }
    }
}

struct SelectOption<Value: Hashable> {
    var value: Value
    var title: String
    var spokenTitle: String?
    var startsSection = false

    @MainActor
    static func entries(_ options: [SelectOption], selection: Binding<Value>) -> [MenuEntry] {
        options.flatMap { option -> [MenuEntry] in
            let item = MenuItem(
                title: option.title, spokenTitle: option.spokenTitle,
                isChecked: option.value == selection.wrappedValue
            ) {
                if option.value != selection.wrappedValue { selection.wrappedValue = option.value }
            }
            return option.startsSection ? [.separator, .item(item)] : [.item(item)]
        }
    }
}

struct SelectField<Value: Hashable>: View {
    let label: String
    let options: [SelectOption<Value>]
    @Binding var selection: Value
    var width = FieldWidth.regular
    @State private var menu = MenuPresenter()

    private var chosen: SelectOption<Value>? { options.first { $0.value == selection } }

    var body: some View {
        Button(action: showOptions) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(chosen?.title ?? "")
                    .textStyle(.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .icon(IconSize.chevron, weight: .semibold)
                    .foregroundStyle(Color(.text2))
            }
        }
        .buttonStyle(SelectButtonStyle(isOpen: menu.isOpen))
        .frame(width: width)
        .menuAnchor(menu)
        .onKeyPress(keys: [.downArrow, .upArrow]) { _ in
            showOptions()
            return .handled
        }
        .accessibilityLabel(label)
        .accessibilityValue(chosen.map { $0.spokenTitle ?? $0.title } ?? "")
        .accessibilityHint(Text("Opens a list of choices", bundle: .module))
    }

    private func showOptions() {
        menu.open(SelectOption.entries(options, selection: $selection), label: label, placement: .field)
    }
}

private struct SelectButtonStyle: ButtonStyle {
    let isOpen: Bool

    func makeBody(configuration: Configuration) -> some View {
        Surface(isOpen: isOpen, configuration: configuration)
    }

    private struct Surface: View {
        let isOpen: Bool
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.control)
            configuration.label
                .foregroundStyle(Color(.text))
                .padding(.leading, 9)
                .padding(.trailing, 8)
                .frame(height: ControlHeight.regular)
                .background {
                    shape.fill(Color(.bgSunken))
                    if configuration.isPressed { shape.fill(Color(.bgPress)) }
                    shape.strokeBorder(isEnabled && (isHovered || isOpen) ? Color(.text3) : Color(.controlBorder))
                }
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(.rect)
                .pressableFocus(isFocused, radius: Radius.control)
                .onHover { isHovered = $0 }
        }
    }
}

extension View {
    func fieldFrame(isFocused: Bool, isInvalid: Bool) -> some View {
        modifier(FieldFrame(isFocused: isFocused, isInvalid: isInvalid))
    }

    fileprivate func fieldHalo(_ isFocused: Bool, radius: CGFloat) -> some View {
        modifier(FieldHalo(isFocused: isFocused, radius: radius))
    }
}

private struct FieldHalo: ViewModifier {
    private static let width: CGFloat = 3

    let isFocused: Bool
    let radius: CGFloat
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        content.overlay {
            if isFocused, activeState != .inactive {
                RoundedRectangle(cornerRadius: radius + Self.width)
                    .strokeBorder(Color(.saffron).opacity(0.42), lineWidth: Self.width)
                    .padding(-Self.width)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct FieldFrame: ViewModifier {
    let isFocused: Bool
    let isInvalid: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control)
        content
            .textStyle(.body)
            .foregroundStyle(Color(.text))
            .frame(height: ControlHeight.regular)
            .background {
                shape.fill(Color(.bgSunken))
                shape.strokeBorder(isInvalid ? Color(.dangerInk) : isFocused ? Color(.focus) : Color(.text3))
            }
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.75)
            .fieldHalo(isFocused, radius: Radius.control)
    }
}

struct TitleEditor: View {
    private static let inset = CGSize(width: 6, height: 2)

    let label: String
    let end: (_ typed: String?, _ byKeyboard: Bool) -> Void
    @State private var draft: String
    @State private var isEnded = false
    @FocusState private var isFocused: Bool

    init(label: String, title: String, end: @escaping (_ typed: String?, _ byKeyboard: Bool) -> Void) {
        self.label = label
        self.end = end
        _draft = State(initialValue: title)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control)
        TextField(text: $draft, axis: .vertical) { Text(label) }
            .textFieldStyle(.plain)
            .labelsHidden()
            .textStyle(.title)
            .foregroundStyle(Color(.text))
            .focused($isFocused)
            .accessibilityLabel(label)
            .onSubmit { finish(keeping: true, byKeyboard: true) }
            .onExitCommand { finish(keeping: false, byKeyboard: true) }
            .onChange(of: isFocused) { _, focused in
                if !focused { finish(keeping: true, byKeyboard: false) }
            }
            .task { isFocused = true }
            .onDisappear { finish(keeping: true, byKeyboard: false) }
            .padding(.horizontal, Self.inset.width)
            .padding(.vertical, Self.inset.height)
            .background {
                shape.fill(Color(.bgSunken))
                shape.strokeBorder(Color(.focus))
            }
            .background(ClickOutside { finish(keeping: true, byKeyboard: false) })
            .fieldHalo(isFocused, radius: Radius.control)
            .padding(.horizontal, -Self.inset.width)
            .padding(.vertical, -Self.inset.height)
    }

    private func finish(keeping: Bool, byKeyboard: Bool) {
        guard !isEnded else { return }
        isEnded = true
        end(keeping ? draft : nil, byKeyboard)
    }
}

private struct ClickOutside: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Watcher {
        let view = Watcher()
        view.action = action
        return view
    }

    func updateNSView(_ view: Watcher, context: Context) {
        view.action = action
    }

    static func dismantleNSView(_ view: Watcher, coordinator: ()) {
        view.stop()
    }

    final class Watcher: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            if let holder = window.firstResponder as? NSView, isDescendant(of: holder) {
                window.makeFirstResponder(nil)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                self?.notice(event)
                return event
            }
        }

        func stop() {
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
        }

        private func notice(_ event: NSEvent) {
            guard let window, event.window === window else { return }
            if !bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
        }
    }
}
