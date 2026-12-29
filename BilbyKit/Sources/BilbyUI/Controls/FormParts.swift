import SwiftUI

extension EnvironmentValues {
    @Entry var formLayout = FormLayout.sheet
}

struct FormLayout {
    static let sheet = FormLayout(labelWidth: FormLabelWidth.sheet)
    static let engine = FormLayout(labelWidth: FormLabelWidth.engine, labelAlignment: .leading)
    static let general = FormLayout(
        labelWidth: FormLabelWidth.general, labelInk: .text, gap: SettingsSize.generalGap)

    let labelWidth: CGFloat
    var labelAlignment = Alignment.trailing
    var labelInk = ColorResource.text2
    var gap = Spacing.space3

    var contentInset: CGFloat { labelWidth + gap }
}

struct FormRow<Content: View>: View {
    let label: LocalizedStringKey
    var speaksLabel = false
    var spacing: CGFloat = 3
    @ViewBuilder let content: Content
    @Environment(\.formLayout) private var layout

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: layout.gap) {
            Text(label, bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(layout.labelInk))
                .lineLimit(1)
                .fixedSize()
                .frame(width: layout.labelWidth, alignment: layout.labelAlignment)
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

struct KeychainCaption: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Icon(.lock, side: IconSize.small)
                .foregroundStyle(Color(.text2))
            Caption(text)
        }
    }
}

struct Hairline: View {
    var axis = Axis.horizontal

    var body: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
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
                Icon(.chevronRight, side: IconSize.small)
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
                .pressableFocus(isFocused, radius: Radius.option)
                .onHover { isHovered = $0 }
        }
    }
}

struct Spinner: View {
    var track = ColorResource.controlBorder
    var ink = ColorResource.text2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) / 0.8
            ZStack {
                Circle()
                    .stroke(Color(track), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(Color(ink), lineWidth: 2)
                    .rotationEffect(.degrees(turn * 360 - 135))
            }
            .padding(1)
        }
        .frame(width: 12, height: 12)
    }
}
