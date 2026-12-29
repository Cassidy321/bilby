import SwiftUI

struct BilbyButtonStyle: ButtonStyle {
    enum Kind {
        case normal
        case primary
        case quiet
        case danger
        case stop
    }

    enum Size {
        case small
        case regular
        case field
        case large

        var height: CGFloat {
            switch self {
            case .small: ControlHeight.small
            case .regular: ControlHeight.regular
            case .field: ControlHeight.field
            case .large: ControlHeight.large
            }
        }

        var padding: CGFloat {
            switch self {
            case .small: 9
            case .regular: Spacing.space3
            case .field: 14
            case .large: 22
            }
        }

        var radius: CGFloat { self == .field ? Radius.field : Radius.control }
    }

    var kind = Kind.normal
    var size = Size.regular
    var fillsWidth = false
    var isSquare = false
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(
            kind: kind, size: size, fillsWidth: fillsWidth, isSquare: isSquare, isOpen: isOpen,
            configuration: configuration)
    }

    private struct Surface: View {
        let kind: Kind
        let size: Size
        let fillsWidth: Bool
        let isSquare: Bool
        let isOpen: Bool
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        private var isRaised: Bool { kind != .quiet }
        private var isColored: Bool { kind == .primary || kind == .stop }

        private var textStyle: TextStyle {
            size == .small ? (isColored ? .smallStrong : .smallControl) : (isColored ? .strong : .control)
        }

        var body: some View {
            configuration.label
                .textStyle(textStyle)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(ink)
                .padding(.horizontal, isSquare ? 0 : size.padding)
                .frame(width: isSquare ? size.height : nil)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: size.height)
                .background {
                    let shape = RoundedRectangle(cornerRadius: size.radius)
                    shape.fill(fill)
                        .shadow(
                            color: isRaised && isEnabled && !configuration.isPressed
                                ? Color(.shadow).opacity(0.5) : .clear, radius: 0, y: 1)
                    shape.fill(veil)
                    if isRaised { shape.strokeBorder(border) }
                }
                .brightness(
                    kind == .stop && isEnabled ? (configuration.isPressed ? -0.06 : isHovered ? 0.03 : 0) : 0
                )
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(.rect)
                .pressableFocus(isFocused, radius: size.radius)
                .onHover { isHovered = $0 }
        }

        private var ink: Color {
            switch kind {
            case .normal, .quiet: Color(.text)
            case .primary: isEnabled ? Color(.onButton) : Color(.text3)
            case .danger: Color(.dangerInk)
            case .stop: Color(.onStop)
            }
        }

        private var fill: Color {
            switch kind {
            case .quiet: .clear
            case .primary: isEnabled ? Color(.button) : Color(.bgSunken)
            case .normal, .danger: Color(.bgRaised)
            case .stop: Color(.stop)
            }
        }

        private var veil: Color {
            guard isEnabled else { return .clear }
            switch kind {
            case .stop: return .clear
            case .primary: return Color(.onButton).opacity(configuration.isPressed ? 0.24 : isHovered ? 0.12 : 0)
            case .normal, .quiet, .danger:
                if configuration.isPressed { return Color(.bgPress) }
                return isHovered || isOpen ? Color(.bgHover) : .clear
            }
        }

        private var border: Color {
            switch kind {
            case .primary: isEnabled ? .clear : Color(.separator)
            case .stop: .clear
            default: Color(.controlBorder)
            }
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
                .pressableFocus(isFocused, radius: Radius.control)
                .onHover { isHovered = $0 }
        }
    }
}

struct HoverButtonStyle: ButtonStyle {
    let height: CGFloat
    let padding: CGFloat
    var minWidth: CGFloat?
    var isOpen = false
    var isOn = false
    var restingFill = Color.clear

    func makeBody(configuration: Configuration) -> some View {
        Surface(style: self, configuration: configuration)
    }

    private struct Surface: View {
        let style: HoverButtonStyle
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        private var fill: Color {
            guard isEnabled else { return .clear }
            if configuration.isPressed { return Color(.bgPress) }
            if style.isOn { return Color(.bgSelected) }
            return isHovered || style.isOpen ? Color(.bgHover) : .clear
        }

        var body: some View {
            configuration.label
                .padding(.horizontal, style.padding)
                .frame(minWidth: style.minWidth)
                .frame(height: style.height)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Radius.row)
                    shape.fill(style.restingFill)
                    shape.fill(fill)
                }
                .opacity(isEnabled ? 1 : 0.35)
                .contentShape(.rect)
                .pressableFocus(isFocused, radius: Radius.row, offset: 0)
                .onHover { isHovered = $0 }
        }
    }
}

struct FloatingButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    private struct Surface: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .textStyle(.strong)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color(.onButton))
                .padding(.horizontal, Spacing.space3)
                .frame(height: ControlHeight.floating)
                .background {
                    Capsule().fill(Color(.button))
                        .shadow(color: Color(.shadow), radius: 7, y: 4)
                }
                .brightness(configuration.isPressed ? -0.06 : isHovered ? 0.06 : 0)
                .contentShape(.capsule)
                .pressableFocus(isFocused, radius: ControlHeight.floating / 2)
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == FloatingButtonStyle {
    static var floating: Self { FloatingButtonStyle() }
}

struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    private struct Surface: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        private var ink: ColorResource {
            if !isEnabled { return .text3 }
            return isHovered || configuration.isPressed ? .text : .text2
        }

        var body: some View {
            configuration.label
                .textStyle(.small)
                .underline(isEnabled, color: Color(.focus))
                .foregroundStyle(Color(ink))
                .contentShape(.rect)
                .pressableFocus(isFocused, radius: 2)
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
        _ kind: BilbyButtonStyle.Kind = .normal, size: BilbyButtonStyle.Size = .regular, fillsWidth: Bool = false
    ) -> Self {
        BilbyButtonStyle(kind: kind, size: size, fillsWidth: fillsWidth)
    }

    static func bilbySquare(isOpen: Bool = false) -> Self {
        BilbyButtonStyle(isSquare: true, isOpen: isOpen)
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var bilbyIcon: Self { IconButtonStyle() }

    static func bilbyIcon(width: CGFloat, height: CGFloat) -> Self {
        IconButtonStyle(size: CGSize(width: width, height: height))
    }
}
