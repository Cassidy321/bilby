import AppKit
import SwiftUI

struct RecordingBand: View {
    let model: RecordingModel
    var listIsFocused = Binding.constant(false)
    var isDimmed = false

    var body: some View {
        if let recording = model.current {
            Band(model: model, recording: recording, isFocused: listIsFocused)
                .opacity(isDimmed ? ListSize.dimmed : 1)
                .padding(.horizontal, Spacing.space2)
                .padding(.top, BandSize.top)
                .padding(.bottom, BandSize.bottom)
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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.space2) {
                    StageMark(recording: recording)
                        .accessibilityLabel(recording.isStopping ? "" : RecordingText.state(of: recording))
                    BandCounter(recording: recording)
                    if !recording.isStopping {
                        BandBars(recording: recording)
                            .padding(.leading, 2)
                    }
                }
                .frame(height: MiniBarsSize.tallest)
                BandLine(recording: recording)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, model.open)
            if !isOpen, !recording.isStopping { BandStop(stop: model.stop) }
        }
        .padding(.horizontal, BandSize.paddingSide)
        .padding(.top, BandSize.paddingTop)
        .padding(.bottom, BandSize.paddingBottom)
        .background { BandMaterial(isHovered: isHovered && !isOpen) }
        .overlay { if isOpen { BandRing() } }
        .contentShape(.rect)
        .focusRing(isFocused && isOpen, radius: Radius.row, offset: BandSize.focusOffset)
        .onHover { isHovered = $0 }
        .onTapGesture(perform: model.open)
        .help(recording.title)
        .accessibilityElement(children: .contain)
    }
}

private struct BandMaterial: View {
    let isHovered: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
        shape
            .fill(Color(.stage))
            .overlay {
                if isHovered { shape.fill(Color(.stageControl)) }
                shape.strokeBorder(Color(.stageSeparator))
            }
            .shadow(color: Color(.stage).opacity(0.14), radius: 7, y: 4)
            .accessibilityHidden(true)
    }
}

private struct BandRing: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Radius.row + BandSize.ring, style: .continuous)
            .strokeBorder(Color(.bgList), lineWidth: BandSize.ring)
            .overlay {
                RoundedRectangle(cornerRadius: Radius.row + BandSize.ring, style: .continuous)
                    .strokeBorder(Color(.text).opacity(0.5), lineWidth: BandSize.line)
            }
            .padding(-BandSize.ring)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct BandCounter: View {
    let recording: OngoingRecording

    var body: some View {
        Text(Wording.counter(recording.seconds))
            .textStyle(.strong)
            .monospacedDigit()
            .foregroundStyle(Color(.onStage))
            .fixedSize()
            .accessibilityLabel(Wording.spokenLength(Double(recording.seconds)))
    }
}

private struct BandBars: View {
    let recording: OngoingRecording

    var body: some View {
        MiniBars(
            level: MiniBarsShape.level(
                voice: recording.levels.voice, call: recording.levels.call, isVoiceMuted: recording.isMuted))
    }
}

private struct BandLine: View {
    let recording: OngoingRecording

    var body: some View {
        Group {
            if let alert = recording.alert, let text = RecordingText.short(alert) {
                let ink = alert.badge.map { Color($0 == .failure ? .stageDanger : .stageWarn) } ?? Color(.onStage)
                HStack(spacing: 5) {
                    if let badge = alert.badge {
                        Icon(badge == .failure ? .failure : .warning, side: IconSize.small)
                    }
                    ViewThatFits(in: .horizontal) {
                        Text(text)
                        Text(RecordingText.shortest(alert) ?? text)
                    }
                    .textStyle(.smallStrong)
                }
                .foregroundStyle(ink)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(text), \(recording.title)")
            } else if recording.isMuted, !recording.isStopping {
                HStack(spacing: 5) {
                    Icon(.microphoneOff, side: IconSize.small)
                        .foregroundStyle(Color(.onStage2))
                    Text("Your voice is muted", bundle: .module)
                        .textStyle(.smallStrong)
                        .foregroundStyle(Color(.onStage))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(localized("Your voice is muted")), \(recording.title)")
            } else {
                Text(recording.isStopping ? RecordingText.state(of: recording) : recording.title)
                    .textStyle(.small)
                    .foregroundStyle(Color(.onStage2))
            }
        }
        .lineLimit(1)
    }
}

private struct BandStop: View {
    let stop: () -> Void

    var body: some View {
        Button {
            if !NSApp.currentEvent.isKeyRepeat { stop() }
        } label: {
            Text("Stop", bundle: .module)
                .textStyle(.strong)
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(StageButtonStyle(kind: .smallStop))
        .help(Text("Stop Recording", bundle: .module))
        .accessibilityLabel(Text("Stop Recording", bundle: .module))
    }
}
