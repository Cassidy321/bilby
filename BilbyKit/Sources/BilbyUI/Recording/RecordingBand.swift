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
                        .accessibilityLabel(recording.state == .recording ? RecordingText.state(of: recording) : "")
                    BandCounter(recording: recording)
                    if recording.state == .recording { BandEars(recording: recording) }
                }
                .frame(height: EarsSize.inline.maxHeight)
                BandLine(model: model, recording: recording)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, model.open)
            if !isOpen, recording.state != .closing {
                StopButton(model: model, recording: recording, size: .small)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, Spacing.space2)
        .padding(.vertical, RowPadding.band)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.row)
            shape.fill(Color(.bgSunken))
            if isHovered, !isOpen { shape.fill(Color(.bgHover)) }
            shape.strokeBorder(isOpen ? Color(.selectedLine) : Color(.separator), lineWidth: isOpen ? 1.5 : 1)
        }
        .contentShape(.rect)
        .focusRing(isFocused && isOpen, radius: Radius.row, offset: 0)
        .followsPointer(recording.state == .stopped) { model.pointer(isOver: $0, .band) }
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
        Ears(voice: recording.levels.voice, call: recording.levels.call, size: .inline)
            .accessibilityHidden(true)
    }
}

private struct BandLine: View {
    let model: RecordingModel
    let recording: OngoingRecording

    var body: some View {
        Group {
            switch recording.state {
            case .recording: Text(recording.title)
            case .stopped: countdown
            case .closing: Text(RecordingText.state(of: recording))
            }
        }
        .textStyle(.small)
        .monospacedDigit()
        .foregroundStyle(Color(.text2))
        .lineLimit(1)
    }

    private var countdown: some View {
        let seconds = recording.secondsToResume
        return ViewThatFits(in: .horizontal) {
            if model.transcribesAfterwards {
                Text("Stopped · transcription in \(seconds) s", bundle: .module)
                Text("Transcription in \(seconds) s", bundle: .module)
            } else {
                Text("Stopped · \(seconds) s left to resume", bundle: .module)
                Text("\(seconds) s left to resume", bundle: .module)
            }
        }
    }
}

struct StopButton: View {
    let model: RecordingModel
    let recording: OngoingRecording
    let size: BilbyButtonStyle.Size
    var minWidth: CGFloat?

    private var isRecording: Bool { recording.state == .recording }

    private var name: Text {
        isRecording ? Text("Stop Recording", bundle: .module) : Text("Resume Recording", bundle: .module)
    }

    var body: some View {
        Button {
            guard !NSApp.currentEvent.isRepeated else { return }
            if isRecording { model.stop() } else { model.resume() }
        } label: {
            ZStack {
                Text("Stop", bundle: .module)
                    .opacity(isRecording ? 1 : 0)
                Text("Resume", bundle: .module)
                    .opacity(isRecording ? 0 : 1)
            }
            .frame(minWidth: minWidth.map { $0 - 2 * size.padding })
        }
        .buttonStyle(.bilby(isRecording ? .stop : .normal, size: size))
        .help(name)
        .accessibilityLabel(name)
    }
}
