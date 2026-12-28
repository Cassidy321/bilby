import SwiftUI

struct PlayerBar: View {
    let playback: PlaybackModel
    let meetings: MeetingsModel
    let id: UUID

    var body: some View {
        Group {
            switch playback.audio {
            case .missing:
                notice(localized("The audio is no longer in the meeting’s folder."), showsFolder: true)
            case .unreadable:
                notice(localized("The audio file can’t be read. It’s probably damaged."), showsFolder: true)
            case .loading, .ready:
                if playback.isBlockedByRecording {
                    notice(localized("You can play it after the recording: your microphone would pick it up."))
                } else {
                    PlayerControls(playback: playback, text: meetings.text(of: id), gaps: meetings.gaps(of: id))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: PlayerSize.height)
        .background {
            let shape = RoundedRectangle(cornerRadius: PlayerSize.height / 2)
            shape.fill(Color(.stage))
                .shadow(color: Color(.stage).opacity(0.3), radius: 16, y: 12)
            shape.stroke(Color(.stageSeparator))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Player", bundle: .module))
    }

    private func notice(_ text: String, showsFolder: Bool = false) -> some View {
        HStack(spacing: Spacing.space3) {
            PlayButton(playback: playback)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if showsFolder { WarningIcon() }
                Text(text)
                    .textStyle(.body)
                    .foregroundStyle(Color(.onStage))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if showsFolder {
                Button {
                    meetings.showInFinder(id)
                } label: {
                    Text("Show in Finder", bundle: .module)
                        .textStyle(.smallControl)
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(PlayerButtonStyle(kind: .outlined))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 14)
        .padding(.vertical, Spacing.space2)
    }
}

private struct WarningIcon: View {
    var body: some View {
        Icon(.warning, side: IconSize.regular)
            .foregroundStyle(Color(.stageWarn))
    }
}

private struct PlayerControls: View {
    let playback: PlaybackModel
    let text: TranscriptText?
    let gaps: RecordingGaps

    var body: some View {
        HStack(spacing: 2) {
            stepButton(
                .back, icon: .back5, label: localized("Back 5 s"), help: localized("Back 5 s (⌥←)"))
            PlayButton(playback: playback)
                .padding(.horizontal, 3)
            stepButton(
                .forward, icon: .forward5, label: localized("Forward 5 s"),
                help: localized("Forward 5 s (⌥→)"))
            Scrubber(playback: playback, text: text, gaps: gaps)
                .frame(minWidth: PlayerSize.minScrubber)
                .padding(.leading, 3)
                .padding(.trailing, 7)
                .layoutPriority(-1)
            PlayerClock(playback: playback)
            SpeedButton(playback: playback)
                .fixedSize()
                .padding(.leading, 6)
            VolumeButton(playback: playback)
                .fixedSize()
        }
        .padding(.leading, 9)
        .padding(.trailing, Spacing.space3)
    }

    private func stepButton(
        _ command: PlaybackCommand, icon: ImageResource, label: String, help: String
    ) -> some View {
        Button {
            playback.perform(command)
        } label: {
            Icon(icon, side: IconSize.large)
        }
        .buttonStyle(PlayerButtonStyle())
        .help(help)
        .accessibilityLabel(label)
    }
}

private struct PlayButton: View {
    let playback: PlaybackModel

    var body: some View {
        Button(action: playback.toggle) {
            Icon(playback.isPlaying ? .pause : .play, side: IconSize.regular)
        }
        .buttonStyle(PlayerButtonStyle(kind: .play))
        .disabled(!playback.canPlay)
        .help(playback.isPlaying ? Text("Pause (Space)", bundle: .module) : Text("Play (Space)", bundle: .module))
        .accessibilityLabel(playback.isPlaying ? Text("Pause", bundle: .module) : Text("Play", bundle: .module))
    }
}

private struct SpeedButton: View {
    let playback: PlaybackModel
    @State private var menu = MenuPresenter()

    var body: some View {
        Button(action: showMenu) {
            Text(Wording.rate(playback.rate))
                .textStyle(.smallStrong)
                .monospacedDigit()
        }
        .buttonStyle(PlayerButtonStyle(kind: .outlined, isOpen: menu.isOpen))
        .menuAnchor(menu)
        .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
            showMenu()
            return .handled
        }
        .help(Text("Speed", bundle: .module))
        .accessibilityLabel(Text("Speed", bundle: .module))
        .accessibilityValue(Wording.rate(playback.rate))
        .accessibilityHint(Text("Opens a list of choices", bundle: .module))
    }

    private func showMenu() {
        let options = PlaybackMemory.rates.map { SelectOption(value: $0, title: Wording.rate($0)) }
        menu.open(
            SelectOption.entries(options, selection: playback.speed), label: localized("Speed"),
            placement: .speedButton, isOnStage: true)
    }
}

struct VolumeButton: View {
    let playback: PlaybackModel
    @State private var bar = VolumePresenter()

    var body: some View {
        Button(action: showBar) {
            Icon(Self.icon(for: playback.volume), side: IconSize.large)
        }
        .buttonStyle(PlayerButtonStyle(isOpen: bar.isOpen))
        .menuAnchor(bar)
        .onKeyPress(keys: [.upArrow, .downArrow]) { _ in
            showBar()
            return .handled
        }
        .help(Text("Volume", bundle: .module))
        .accessibilityLabel(Text("Volume", bundle: .module))
        .accessibilityValue(Wording.percent(playback.volume))
        .accessibilityHint(Text("Opens a slider", bundle: .module))
        .accessibilityAdjustableAction { direction in
            playback.change(volumeBy: direction == .increment ? 1 : -1)
        }
    }

    nonisolated static func icon(for volume: Double) -> ImageResource {
        volume > 0.5 ? .volume : volume > 0 ? .volumeLow : .volumeOff
    }

    private func showBar() {
        bar.open(for: playback)
    }
}

private struct PlayerClock: View {
    let playback: PlaybackModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            clock(showsLength: true)
            clock(showsLength: false)
        }
        .monospacedDigit()
        .accessibilityHidden(true)
    }

    private func clock(showsLength: Bool) -> some View {
        times(playback.length, showsLength: showsLength)
            .hidden()
            .overlay(alignment: .trailing) { times(playback.shownPosition, showsLength: showsLength) }
    }

    private func times(_ position: TimeInterval, showsLength: Bool) -> some View {
        HStack(spacing: 0) {
            Text(Wording.position(position))
                .textStyle(.smallStrong)
                .foregroundStyle(Color(.onStage))
            if showsLength {
                Text(verbatim: " / \(Wording.position(playback.length))")
                    .textStyle(.small)
                    .foregroundStyle(Color(.onStage2))
            }
        }
        .fixedSize()
    }
}

private struct Scrubber: View {
    let playback: PlaybackModel
    let text: TranscriptText?
    let gaps: RecordingGaps
    @State private var hovered: TimeInterval?
    @FocusState private var isFocused: Bool

    private var shown: PlayerTrack.Shown {
        PlayerTrack.Shown(
            position: playback.shownPosition, length: playback.length,
            rate: playback.isMoving ? playback.rate : 0, gaps: gaps.all)
    }

    var body: some View {
        PlayerTrack(playback: playback, shown: shown) { hovered = $0 }
            .frame(height: PlayerSize.scrubber)
            .focusable(interactions: .activate)
            .focused($isFocused)
            .focusRing(isFocused, radius: Radius.option, offset: 0, color: .saffron)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end], action: move)
            .overlay {
                if let time = playback.scrubbed ?? hovered {
                    PlayerTip(time: time, length: playback.length) { reach in
                        Text(PlaybackText.tip(at: time, within: reach, in: text, gaps: gaps))
                            .monospacedDigit()
                    }
                    .accessibilityHidden(true)
                } else if let missing = PlaybackText.missing(at: playback.position, in: gaps) {
                    PlayerTip(time: playback.position, length: playback.length) { _ in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            WarningIcon()
                            Text(missing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
    }

    private func move(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        switch press.key {
        case .leftArrow: playback.perform(.back)
        case .rightArrow: playback.perform(.forward)
        case .home: playback.move(to: 0)
        default: playback.move(to: playback.length)
        }
        return .handled
    }
}

private struct PlayerTip<Content: View>: View {
    private static var reach: CGFloat { 4 }

    let time: TimeInterval
    let length: TimeInterval
    @ViewBuilder let content: (TimeInterval) -> Content

    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            let track = width - PlayerSize.trackInset * 2
            let x = PlayerTrack.x(of: time, length: length, width: track)
            content(PlayerTrack.time(at: Self.reach, length: length, width: track))
                .textStyle(.small)
                .foregroundStyle(Color(.onStage))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Spacing.space2)
                .padding(.vertical, 3)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Radius.option)
                    shape.fill(Color(.stageRaised))
                    shape.strokeBorder(Color(.stageSeparator))
                }
                .alignmentGuide(.leading) { tip in
                    -max(min(x + PlayerSize.trackInset - tip.width / 2, width - tip.width), 0)
                }
                .alignmentGuide(.top) { $0[.bottom] - 2 }
                .frame(width: width, height: area.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }
}

private struct PlayerButtonStyle: ButtonStyle {
    enum Kind {
        case plain
        case play
        case outlined
    }

    var kind = Kind.plain
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(style: self, configuration: configuration)
    }

    private struct Surface: View {
        let style: PlayerButtonStyle
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        private var isPlay: Bool { style.kind == .play && isEnabled }

        private var height: CGFloat {
            switch style.kind {
            case .plain: PlayerSize.button
            case .play: PlayerSize.playButton
            case .outlined: PlayerSize.outlinedButton
            }
        }

        private var ink: Color {
            if isPlay { return Color(.onAccent) }
            return isEnabled ? Color(.onStage) : Color(.onStage2)
        }

        private var fill: Color {
            if isPlay { return Color(.saffron) }
            if !isEnabled { return Color(.stageControl) }
            if configuration.isPressed || style.isOpen { return Color(.stageSeparator) }
            return isHovered ? Color(.stageControl) : .clear
        }

        var body: some View {
            configuration.label
                .foregroundStyle(ink)
                .padding(.horizontal, style.kind == .outlined ? 9 : 0)
                .frame(minWidth: style.kind == .outlined ? PlayerSize.speedWidth : height)
                .frame(height: height)
                .background {
                    Capsule().fill(fill)
                    if style.kind == .outlined { Capsule().strokeBorder(Color(nsColor: .playerOutline)) }
                }
                .brightness(isPlay ? (configuration.isPressed ? -0.06 : isHovered ? 0.06 : 0) : 0)
                .contentShape(.capsule)
                .pressableFocus(
                    isFocused, radius: height / 2, offset: style.kind == .play ? 2 : 0, color: .saffron
                )
                .onHover { isHovered = $0 }
        }
    }
}
