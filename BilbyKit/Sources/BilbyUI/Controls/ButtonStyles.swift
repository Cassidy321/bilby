import SwiftUI

struct BilbyButtonStyle: ButtonStyle {
    enum Kind {
        case normal
        case primary
        case quiet
        case danger
    }

    var kind = Kind.normal
    var isSmall = false
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(kind: kind, isSmall: isSmall, fillsWidth: fillsWidth, configuration: configuration)
    }

    private struct Surface: View {
        let kind: Kind
        let isSmall: Bool
        let fillsWidth: Bool
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        private var isRaised: Bool { kind != .quiet }

        var body: some View {
            configuration.label
                .textStyle(isSmall ? .small : kind == .primary ? .strong : .control)
                .fontWeight(kind == .primary ? .semibold : .medium)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(ink)
                .padding(.horizontal, isSmall ? 9 : Spacing.space3)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: isSmall ? ControlHeight.small : ControlHeight.regular)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Radius.control)
                    shape.fill(fill)
                        .shadow(
                            color: isRaised && isEnabled && !configuration.isPressed
                                ? Color(.shadow).opacity(0.5) : .clear, radius: 0, y: 1)
                    shape.fill(veil)
                    if isRaised { shape.strokeBorder(border) }
                }
                .brightness(
                    kind == .primary && isEnabled ? (configuration.isPressed ? -0.06 : isHovered ? 0.03 : 0) : 0
                )
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(.rect)
                .focusRing(isFocused, radius: Radius.control)
                .onHover { isHovered = $0 }
        }

        private var ink: Color {
            switch kind {
            case .normal, .quiet: Color(.text)
            case .primary: isEnabled ? Color(.onAccent) : Color(.text3)
            case .danger: Color(.dangerInk)
            }
        }

        private var fill: Color {
            switch kind {
            case .quiet: .clear
            case .primary: isEnabled ? Color(.saffron) : Color(.bgSunken)
            case .normal: Color(.bgRaised)
            case .danger: isHovered && isEnabled ? Color(.bgPanel) : Color(.bgRaised)
            }
        }

        private var veil: Color {
            guard isEnabled, kind != .primary else { return .clear }
            if configuration.isPressed { return Color(.bgPress) }
            return isHovered && kind != .danger ? Color(.bgHover) : .clear
        }

        private var border: Color {
            guard kind == .primary else { return Color(.controlBorder) }
            return isEnabled ? Color(.accentBorder) : Color(.separator)
        }
    }
}

struct IconButtonStyle: ButtonStyle {
    var size = CGSize(width: 28, height: 28)

    func makeBody(configuration: Configuration) -> some View {
        Surface(size: size, configuration: configuration)
    }

    private struct Surface: View {
        let size: CGSize
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let isLit = isEnabled && (isHovered || configuration.isPressed)
            configuration.label
                .foregroundStyle(isLit ? Color(.text) : Color(.text2))
                .frame(width: size.width, height: size.height)
                .background(
                    isLit ? (configuration.isPressed ? Color(.bgPress) : Color(.bgHover)) : .clear,
                    in: .rect(cornerRadius: Radius.control)
                )
                .opacity(isEnabled ? 1 : 0.42)
                .contentShape(.rect)
                .focusRing(isFocused, radius: Radius.control)
                .onHover { isHovered = $0 }
        }
    }
}

struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    private struct Surface: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .textStyle(.small)
                .underline(color: Color(.focus))
                .foregroundStyle(isHovered || configuration.isPressed ? Color(.text) : Color(.text2))
                .contentShape(.rect)
                .focusRing(isFocused, radius: 2)
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == LinkButtonStyle {
    static var bilbyLink: Self { LinkButtonStyle() }
}

extension ButtonStyle where Self == BilbyButtonStyle {
    static var bilby: Self { BilbyButtonStyle() }

    static func bilby(
        _ kind: BilbyButtonStyle.Kind = .normal, isSmall: Bool = false, fillsWidth: Bool = false
    ) -> Self {
        BilbyButtonStyle(kind: kind, isSmall: isSmall, fillsWidth: fillsWidth)
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var bilbyIcon: Self { IconButtonStyle() }

    static func bilbyIcon(width: CGFloat, height: CGFloat) -> Self {
        IconButtonStyle(size: CGSize(width: width, height: height))
    }
}
