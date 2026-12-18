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
        .frame(maxWidth: .infinity)
        .background {
            let shape = RoundedRectangle(cornerRadius: PlayerSize.radius)
            shape.fill(Color(nsColor: .playerSurface))
                .shadow(color: Color(.shadow), radius: 16, y: 12)
            shape.stroke(Color(.separator))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Player", bundle: .module))
    }

    private func notice(_ text: String, showsFolder: Bool = false) -> some View {
        HStack(spacing: Spacing.space1) {
            PlayButton(playback: playback)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if showsFolder { StatusIcon(badge: .warning) }
                Text(text)
                    .textStyle(.body)
                    .foregroundStyle(Color(.text2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Spacing.space3)
            if showsFolder {
                Button {
                    meetings.showInFinder(id)
                } label: {
                    Text("Show in Finder", bundle: .module)
                }
                .buttonStyle(.bilby(size: .small))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .frame(minHeight: PlayerSize.noticeHeight)
    }
}

private struct PlayerControls: View {
    let playback: PlaybackModel
    let text: TranscriptText?
    let gaps: RecordingGaps

    var body: some View {
        VStack(spacing: 2) {
            Scrubber(playback: playback, text: text, gaps: gaps)
                .padding(.horizontal, 18 - PlayerSize.trackInset)
            HStack(spacing: Spacing.space1) {
                stepButton(
                    .back, symbol: "gobackward.5", label: localized("Back 5 s"), help: localized("Back 5 s (⌥←)"))
                PlayButton(playback: playback)
                stepButton(
                    .forward, symbol: "goforward.5", label: localized("Forward 5 s"),
                    help: localized("Forward 5 s (⌥→)"))
                SpeedButton(playback: playback)
                    .fixedSize()
                VolumeButton(playback: playback)
                    .fixedSize()
                Spacer(minLength: Spacing.space1)
                MissingSound(playback: playback, gaps: gaps)
                    .layoutPriority(1)
                PlayerClock(playback: playback)
            }
            .padding(.leading, 10)
            .padding(.trailing, 18)
        }
        .padding(.top, 6)
        .padding(.bottom, 7)
    }

    private func stepButton(
        _ command: PlaybackCommand, symbol: String, label: String, help: String
    ) -> some View {
        Button {
            playback.perform(command)
        } label: {
            Image(systemName: symbol)
                .icon(15)
        }
        .foregroundStyle(Color(.text))
        .buttonStyle(.player)
        .help(help)
        .accessibilityLabel(label)
    }
}

private struct PlayButton: View {
    let playback: PlaybackModel

    var body: some View {
        Button(action: playback.toggle) {
            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                .icon(15)
        }
        .foregroundStyle(Color(.text))
        .buttonStyle(.player)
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
                .textStyle(.strong)
                .monospacedDigit()
        }
        .foregroundStyle(Color(.text))
        .buttonStyle(.player(minWidth: PlayerSize.speedWidth, isOpen: menu.isOpen))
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
            SelectOption.entries(options, selection: playback.speed), label: localized("Speed"), placement: .speedButton
        )
    }
}

struct VolumeButton: View {
    let playback: PlaybackModel
    @State private var bar = VolumePresenter()

    var body: some View {
        Button(action: showBar) {
            Image(systemName: Self.symbol(for: playback.volume), variableValue: playback.volume)
                .icon(15)
                .frame(width: PlayerSize.volumeIcon)
        }
        .foregroundStyle(Color(.text))
        .buttonStyle(.player(isOpen: bar.isOpen))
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

    nonisolated static func symbol(for volume: Double) -> String {
        volume > 0 ? "speaker.wave.3.fill" : "speaker.slash.fill"
    }

    private func showBar() {
        bar.open(for: playback)
    }
}

private struct MissingSound: View {
    let playback: PlaybackModel
    let gaps: RecordingGaps

    var body: some View {
        if let missing = PlaybackText.missing(at: playback.shownPosition, in: gaps) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                StatusIcon(badge: .warning)
                Text(missing)
                    .textStyle(.small)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
            }
            .padding(.trailing, Spacing.space2)
            .help(missing)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct PlayerClock: View {
    let playback: PlaybackModel

    var body: some View {
        HStack(spacing: 0) {
            Text(Wording.position(playback.shownPosition))
                .textStyle(.smallStrong)
                .foregroundStyle(Color(.text))
            Text(verbatim: " / \(Wording.position(playback.length))")
                .textStyle(.small)
                .foregroundStyle(Color(.text2))
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityHidden(true)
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
            .focusRing(isFocused, radius: Radius.option, offset: 0)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end], action: move)
            .overlay {
                if let time = playback.scrubbed ?? hovered {
                    PlayerTip(time: time, length: playback.length, text: text, gaps: gaps)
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

private struct PlayerTip: View {
    private static let reach: CGFloat = 4

    let time: TimeInterval
    let length: TimeInterval
    let text: TranscriptText?
    let gaps: RecordingGaps

    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            let track = width - PlayerSize.trackInset * 2
            let x = PlayerTrack.x(of: time, length: length, width: track)
            let reach = PlayerTrack.time(at: Self.reach, length: length, width: track)
            Text(PlaybackText.tip(at: time, within: reach, in: text, gaps: gaps))
                .textStyle(.small)
                .monospacedDigit()
                .foregroundStyle(Color(.bg))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Spacing.space2)
                .padding(.vertical, 3)
                .background(Color(.text), in: .rect(cornerRadius: Radius.option))
                .alignmentGuide(.leading) { tip in
                    -min(max(x + PlayerSize.trackInset - tip.width / 2, 0), width - tip.width)
                }
                .alignmentGuide(.top) { $0[.bottom] - 2 }
                .frame(width: width, height: area.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension ButtonStyle where Self == HoverButtonStyle {
    fileprivate static var player: Self { player() }

    fileprivate static func player(minWidth: CGFloat = PlayerSize.button.width, isOpen: Bool = false) -> Self {
        HoverButtonStyle(height: PlayerSize.button.height, padding: 6, minWidth: minWidth, isOpen: isOpen)
    }
}
