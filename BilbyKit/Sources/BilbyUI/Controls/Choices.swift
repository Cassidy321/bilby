import SwiftUI

struct SegmentedChoice<Value: Hashable>: View {
    let label: String
    let options: [SelectOption<Value>]
    @Binding var selection: Value
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                segment(option)
            }
        }
        .padding(2)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.control)
            shape.fill(Color(.bgSunken))
            shape.strokeBorder(Color(.separator))
        }
        .fixedSize()
        .focusable(interactions: .activate)
        .focused($isFocused)
        .onMoveCommand(perform: move)
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
    }

    private func segment(_ option: SelectOption<Value>) -> some View {
        let isSelected = option.value == selection
        let radius = Radius.control - 2
        return ZStack {
            Text(option.title)
                .textStyle(.strong)
                .foregroundStyle(Color(.text))
                .opacity(isSelected ? 1 : 0)
            Text(option.title)
                .textStyle(.control)
                .foregroundStyle(Color(.text2))
                .opacity(isSelected ? 0 : 1)
        }
        .padding(.horizontal, Spacing.space3)
        .frame(height: ControlHeight.regular - 4)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: radius)
                    .fill(Color(.bgRaised))
                    .shadow(color: Color(.shadow), radius: 1, y: 1)
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color(.separator))
            }
        }
        .contentShape(.rect)
        .focusRing(isFocused && isSelected, radius: radius)
        .onTapGesture { selection = option.value }
    }

    private func move(_ direction: MoveCommandDirection) {
        guard let index = options.firstIndex(where: { $0.value == selection }) else { return }
        let offset = direction == .right || direction == .down ? 1 : options.count - 1
        selection = options[(index + offset) % options.count].value
    }
}

struct BilbySwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
        }
        .buttonStyle(SwitchButtonStyle(isOn: configuration.isOn))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .accessibilityElement(children: .combine)
        }
    }
}

struct IconToggleStyle: ToggleStyle {
    let icon: ImageResource

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Icon(icon, side: IconSize.slot)
                .foregroundStyle(configuration.isOn ? Color(.text) : Color(.text2))
        }
        .buttonStyle(
            HoverButtonStyle(
                height: ControlHeight.engineButton, padding: 0, minWidth: ControlHeight.engineButton,
                isOn: configuration.isOn)
        )
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.button)
        }
    }
}

private struct SwitchButtonStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Surface(isOn: isOn, label: configuration.label)
    }

    private struct Surface<Label: View>: View {
        let isOn: Bool
        let label: Label
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.space2) {
                track
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4.5 }
                label
                    .textStyle(.body)
                    .foregroundStyle(Color(.text))
            }
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.5)
        }

        private var track: some View {
            Capsule()
                .fill(isOn ? Color(.button) : Color(.bgPress))
                .overlay { Capsule().strokeBorder(isOn ? .clear : Color(.controlBorder)) }
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? Color(.onButton) : Color(.switchKnob))
                        .overlay { if !isOn { Circle().strokeBorder(Color(.selectedBorder)) } }
                        .shadow(color: Color(.shadow), radius: 1, y: 1)
                        .padding(2)
                }
                .frame(width: SwitchSize.width, height: SwitchSize.height)
                .pressableFocus(radius: 9)
                .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: isOn)
        }
    }
}
