import SwiftUI

extension EnvironmentValues {
    @Entry var formLabelWidth = FormLabelWidth.settings
}

struct FormRow<Content: View>: View {
    let label: LocalizedStringKey
    var speaksLabel = false
    var spacing: CGFloat = 3
    @ViewBuilder let content: Content
    @Environment(\.formLabelWidth) private var labelWidth

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.space3) {
            Text(label, bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(.text))
                .lineLimit(1)
                .fixedSize()
                .frame(width: labelWidth, alignment: .trailing)
                .accessibilityHidden(!speaksLabel)
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .frame(maxWidth: .infinity, minHeight: ControlHeight.regular, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }
}

struct Caption: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text, bundle: .module)
            .textStyle(.small)
            .foregroundStyle(Color(.text2))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FieldError: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text, bundle: .module)
            .textStyle(.small)
            .foregroundStyle(Color(.dangerInk))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

struct DisclosureToggle: View {
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.15)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .icon(IconSize.chevron, weight: .semibold)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(title, bundle: .module)
            }
            .fixedSize()
        }
        .buttonStyle(DisclosureButtonStyle())
        .accessibilityValue(Text(isExpanded ? "Shown" : "Hidden", bundle: .module))
    }
}

private struct DisclosureButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    private struct Surface: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .textStyle(.control)
                .foregroundStyle(isHovered || configuration.isPressed ? Color(.text) : Color(.text2))
                .padding(.horizontal, Spacing.space1)
                .padding(.vertical, 2)
                .contentShape(.rect)
                .focusRing(isFocused, radius: Radius.option)
                .onHover { isHovered = $0 }
        }
    }
}

struct Spinner: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) / 0.8
            ZStack {
                Circle()
                    .stroke(Color(.controlBorder), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(Color(.text2), lineWidth: 2)
                    .rotationEffect(.degrees(turn * 360 - 135))
            }
            .padding(1)
        }
        .frame(width: 12, height: 12)
    }
}
