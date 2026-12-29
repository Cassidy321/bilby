import SwiftUI

struct StageButtonStyle: ButtonStyle {
    enum Kind {
        case plain
        case play
        case outlined
        case record
        case stop
        case smallStop
    }

    var kind = Kind.plain
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(style: self, configuration: configuration)
    }

    private struct Surface: View {
        let style: StageButtonStyle
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        private var isPlay: Bool { style.kind == .play && isEnabled }
        private var isStop: Bool { style.kind == .stop || style.kind == .smallStop }
        private var isRecord: Bool { style.kind == .record }
        private var isColored: Bool { isPlay || isStop || isRecord }

        private var height: CGFloat {
            switch style.kind {
            case .plain: PlayerSize.button
            case .play: PlayerSize.playButton
            case .outlined: PlayerSize.outlinedButton
            case .record, .stop: ControlHeight.stop
            case .smallStop: ControlHeight.smallStop
            }
        }

        private var radius: CGFloat {
            switch style.kind {
            case .record, .stop: Radius.menu
            case .smallStop: Radius.control
            case .plain, .play, .outlined: height / 2
            }
        }

        private var ink: Color {
            if isStop { return Color(.onStop) }
            if isRecord { return Color(.stage) }
            if isPlay { return Color(.onAccent) }
            return isEnabled ? Color(.onStage) : Color(.onStage2)
        }

        private var fill: Color {
            if isStop { return Color(.stop) }
            if isRecord { return Color(.onStage) }
            if isPlay { return Color(.saffron) }
            if !isEnabled { return Color(.stageControl) }
            if configuration.isPressed || style.isOpen { return Color(.stageSeparator) }
            return isHovered ? Color(.stageControl) : .clear
        }

        private var padding: (leading: CGFloat, trailing: CGFloat) {
            switch style.kind {
            case .plain, .play: (0, 0)
            case .outlined: (9, 9)
            case .record, .stop: (15, 18)
            case .smallStop: (10, 10)
            }
        }

        var body: some View {
            configuration.label
                .foregroundStyle(ink)
                .padding(.leading, padding.leading)
                .padding(.trailing, padding.trailing)
                .frame(minWidth: style.kind == .outlined ? PlayerSize.speedWidth : height)
                .frame(height: height)
                .background {
                    if isStop {
                        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                        shape.fill(fill)
                            .shadow(color: style.kind == .stop ? Color(.stop).opacity(0.35) : .clear, radius: 7, y: 4)
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color(.onStop).opacity(0.18), .clear], startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.12)))
                    } else if isRecord {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(fill)
                            .shadow(color: Color(.stage).opacity(0.35), radius: 7, y: 4)
                    } else {
                        Capsule().fill(fill)
                        if style.kind == .outlined { Capsule().strokeBorder(Color(nsColor: .playerOutline)) }
                    }
                }
                .brightness(isColored ? (configuration.isPressed ? -0.06 : isHovered ? 0.06 : 0) : 0)
                .contentShape(.rect(cornerRadius: radius))
                .pressableFocus(
                    isFocused, radius: radius, offset: style.kind == .plain || style.kind == .outlined ? 0 : 2,
                    color: .saffron
                )
                .onHover { isHovered = $0 }
        }
    }
}
