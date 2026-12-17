import AppKit
import SwiftUI

struct RecordingBand: View {
    let model: RecordingModel
    var listIsFocused = Binding.constant(false)
    var isDimmed = false

    var body: some View {
        if let recording = model.current {
            Band(model: model, recording: recording, isFocused: listIsFocused)
                .opacity(isDimmed ? 0.6 : 1)
                .padding(.horizontal, Spacing.space2)
                .padding(.bottom, 6)
                .id(recording.id)
        }
    }
}

private struct Band: View {
    let model: RecordingModel
    let recording: OngoingRecording
    @Binding var isFocused: Bool
    @State private var isHovered = false

    private var isOpen: Bool { model.isShown }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Spacing.space2) {
                    RecordingMark(recording: recording)
                        .accessibilityLabel(recording.isStopping ? "" : RecordingText.state(of: recording))
                    BandCounter(recording: recording)
                    if !recording.isStopping { BandEars(recording: recording) }
                }
                .frame(height: EarsSize.inline.maxHeight)
                BandLine(recording: recording)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, model.open)
            if !isOpen, !recording.isStopping { BandStop(stop: model.stop) }
        }
        .padding(.leading, 10)
        .padding(.trailing, Spacing.space2)
        .padding(.vertical, RowPadding.band)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.row)
            shape.fill(Color(.bgSunken))
            BandTint(recording: recording, shape: shape)
            if isHovered, !isOpen { shape.fill(Color(.bgHover)) }
            shape.strokeBorder(isOpen ? Color(.selectedLine) : Color(.separator), lineWidth: isOpen ? 1.5 : 1)
        }
        .contentShape(.rect)
        .focusRing(isFocused && isOpen, radius: Radius.row, offset: 0)
        .onHover { isHovered = $0 }
        .onTapGesture(perform: model.open)
        .help(recording.title)
        .accessibilityElement(children: .contain)
    }
}

private struct BandCounter: View {
    let recording: OngoingRecording

    var body: some View {
        Text(Wording.counter(recording.seconds))
            .textStyle(.strong)
            .monospacedDigit()
            .foregroundStyle(Color(.text))
            .fixedSize()
            .accessibilityLabel(Wording.spokenLength(Double(recording.seconds)))
    }
}

private struct BandEars: View {
    let recording: OngoingRecording

    var body: some View {
        Ears(
            voice: recording.levels.voice, call: recording.levels.call, size: .inline, isVoiceMuted: recording.isMuted
        )
        .accessibilityHidden(true)
    }
}

private struct BandLine: View {
    let recording: OngoingRecording

    var body: some View {
        Group {
            if let alert = recording.alert, let text = RecordingText.short(alert) {
                HStack(spacing: 5) {
                    if let badge = alert.badge {
                        StatusIcon(badge: badge)
                            .frame(width: IconSize.small)
                    }
                    ViewThatFits(in: .horizontal) {
                        Text(text)
                        Text(RecordingText.shortest(alert) ?? text)
                    }
                    .textStyle(.smallStrong)
                    .foregroundStyle(Color(.text))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(text), \(recording.title)")
            } else if recording.isMuted, !recording.isStopping {
                HStack(spacing: 5) {
                    Image(systemName: "mic.slash")
                        .icon(IconSize.small)
                        .foregroundStyle(Color(.text2))
                        .frame(width: IconSize.small)
                    Text("Your voice is muted", bundle: .module)
                        .textStyle(.smallStrong)
                        .foregroundStyle(Color(.text))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(localized("Your voice is muted")), \(recording.title)")
            } else {
                Text(recording.isStopping ? RecordingText.state(of: recording) : recording.title)
                    .textStyle(.small)
                    .foregroundStyle(Color(.text2))
            }
        }
        .lineLimit(1)
    }
}

private struct BandTint: View {
    let recording: OngoingRecording
    let shape: RoundedRectangle

    var body: some View {
        if let alert = recording.alert, alert.kind.isSerious {
            shape.fill(alert.badge == .failure ? Color(.dangerInk).opacity(0.1) : Color(.warnInk).opacity(0.12))
        }
    }
}

private struct BandStop: View {
    let stop: () -> Void

    var body: some View {
        Button {
            if !NSApp.currentEvent.isKeyRepeat { stop() }
        } label: {
            Text("Stop", bundle: .module)
        }
        .buttonStyle(.bilby(.stop, size: .small))
        .help(Text("Stop Recording", bundle: .module))
        .accessibilityLabel(Text("Stop Recording", bundle: .module))
    }
}
