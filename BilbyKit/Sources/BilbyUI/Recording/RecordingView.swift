import AppKit
import SwiftUI

struct RecordingView: View {
    let recording: OngoingRecording
    let model: RecordingModel
    let engines: EnginesModel
    @State private var isShort = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(recording.title)
                    .textStyle(.title)
                    .foregroundStyle(Color(.text))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 6)
                Text(
                    "\(Wording.capitalized(Wording.day(recording.startedAt, now: .now))) · \(Wording.time(recording.startedAt))"
                )
                .textStyle(.body)
                .monospacedDigit()
                .foregroundStyle(Color(.text2))
                VStack(spacing: isShort ? Spacing.space3 : RecordingSize.blockGap) {
                    RecordingStage(recording: recording, model: model)
                    RecordingAlertCard(recording: recording, giveFocusBack: model.giveFocusBack)
                    RecordingFacts(recording: recording, engines: engines)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, isShort ? Spacing.space4 : RecordingSize.stageTop)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ReaderSize.margin)
            .padding(.top, ReaderSize.top)
            .padding(.bottom, ReaderSize.margin)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: Bool.self) {
            $0.size.height < RecordingSize.shortWindow
        } action: {
            isShort = $0
        }
    }
}

private struct RecordingStage: View {
    let recording: OngoingRecording
    let model: RecordingModel
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.space4) {
            VStack(spacing: 10) {
                RecordingState(recording: recording)
                RecordingCounter(recording: recording)
                RecordingSources(recording: recording, model: model)
                    .padding(.top, Spacing.space3)
            }
            .background {
                Color.clear
                    .contentShape(.rect)
                    .focusable(interactions: .edit)
                    .focused($isFocused)
                    .accessibilityElement()
                    .accessibilityLabel(RecordingText.state(of: recording))
                    .accessibilitySortPriority(1)
            }
            .focusRing(isFocused, radius: Radius.panel, offset: 8)
            .onChange(of: model.awaitsFocus, initial: true) {
                guard model.awaitsFocus else { return }
                model.awaitsFocus = false
                isFocused = true
            }
            .accessibilityElement(children: .contain)
            if recording.isStopping {
                StoppingNote()
                    .frame(height: ControlHeight.large)
            } else {
                Button {
                    if !NSApp.currentEvent.isKeyRepeat { model.stop() }
                } label: {
                    Text("Stop", bundle: .module)
                        .frame(minWidth: RecordingSize.stopButton - 2 * BilbyButtonStyle.Size.large.padding)
                }
                .buttonStyle(.bilby(.stop, size: .large))
                .keyboardShortcut(".")
                .help(Text("Stop Recording", bundle: .module))
            }
        }
    }
}

private struct RecordingState: View {
    let recording: OngoingRecording

    private var name: Text {
        if recording.isStopping { return Text(RecordingText.state(of: recording)) }
        return recording.isOpening ? Text("Starting…", bundle: .module) : Text("Recording", bundle: .module)
    }

    var body: some View {
        HStack(spacing: 7) {
            RecordingMark(recording: recording)
            name
                .textStyle(.strong)
                .foregroundStyle(Color(.text))
        }
        .accessibilityHidden(true)
    }
}

struct RecordingMark: View {
    let recording: OngoingRecording

    var body: some View {
        Group {
            if recording.isStopping {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(.text3))
            } else {
                Circle()
                    .fill(recording.isOpening ? Color(.text3) : Color(.record))
            }
        }
        .frame(width: RecordingSize.dot, height: RecordingSize.dot)
    }
}

private struct RecordingCounter: View {
    let recording: OngoingRecording

    var body: some View {
        Text(Wording.counter(recording.seconds))
            .textStyle(.counter)
            .monospacedDigit()
            .foregroundStyle(recording.isStopping ? Color(.text2) : Color(.text))
            .accessibilityLabel(Text("Length", bundle: .module))
            .accessibilityValue(Wording.spokenLength(Double(recording.seconds)))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct RecordingSources: View {
    let recording: OngoingRecording
    let model: RecordingModel

    var body: some View {
        let voice = RecordingText.voice(in: recording)
        let call = RecordingText.call(
            recording.call, isOpening: recording.isOpening, hasHeardNothing: recording.hasHeardNothing)
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .trailing, spacing: 9) {
                RecordingSource(
                    name: voice.name, source: voice.source, isMissing: recording.isVoiceLost, alignment: .trailing,
                    isDimmed: recording.isStopping)
                if model.canMute { MuteButton(isMuted: recording.isMuted, model: model) }
            }
            RecordingEars(recording: recording)
                .opacity(recording.isStopping ? 0.55 : 1)
            RecordingSource(
                name: call.name, source: call.source, alignment: .leading, isDimmed: recording.isStopping)
        }
        .frame(minHeight: RecordingSize.sources, alignment: .top)
    }
}

private struct MuteButton: View {
    let isMuted: Bool
    let model: RecordingModel
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            if !NSApp.currentEvent.isKeyRepeat { model.toggleMute() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isMuted ? "mic.slash" : "mic")
                    .icon(IconSize.small)
                    .frame(width: IconSize.small)
                isMuted ? Text("Unmute my voice", bundle: .module) : Text("Mute my voice", bundle: .module)
            }
        }
        .buttonStyle(.bilby(size: .small))
        .focused($isFocused)
        .help(
            isMuted ? Text("Unmute my voice (⇧⌘M)", bundle: .module) : Text("Mute my voice (⇧⌘M)", bundle: .module)
        )
        .onDisappear {
            if isFocused { model.giveFocusBack() }
        }
    }
}

private struct RecordingEars: View {
    let recording: OngoingRecording

    var body: some View {
        Ears(
            voice: recording.levels.voice, call: recording.levels.call, size: .recording,
            isInCall: recording.call != .none, isVoiceMuted: recording.isMuted
        )
        .accessibilityHidden(recording.isStopping)
    }
}

private struct RecordingSource: View {
    let name: String
    let source: String
    var isMissing = false
    let alignment: HorizontalAlignment
    let isDimmed: Bool

    var body: some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(name)
                .textStyle(.strong)
                .foregroundStyle(isMissing ? Color(.dangerInk) : isDimmed ? Color(.text2) : Color(.text))
            Text(source)
                .textStyle(.small)
                .lineSpacing(2)
                .foregroundStyle(Color(.text2))
        }
        .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: RecordingSize.side, alignment: Alignment(horizontal: alignment, vertical: .top))
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
    }
}

private struct StoppingNote: View {
    @State private var isLong = false

    var body: some View {
        HStack(spacing: 6) {
            Spinner()
            Text("Saving the audio…", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
        }
        .opacity(isLong ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            isLong = true
        }
    }
}

private struct RecordingFacts: View {
    let recording: OngoingRecording
    let engines: EnginesModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.space4) {
            Hairline()
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
                row(Text("On your Mac", bundle: .module), RecordingText.disk(recording.disk))
                row(Text("Next", bundle: .module), RecordingText.next(engines, call: recording.call))
            }
        }
        .frame(maxWidth: RecordingSize.facts, alignment: .leading)
    }

    private func row(_ name: Text, _ fact: String) -> some View {
        GridRow {
            name
                .foregroundStyle(Color(.text2))
                .fixedSize()
            Text(fact)
                .monospacedDigit()
                .foregroundStyle(Color(.text))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textStyle(.body)
        .accessibilityElement(children: .combine)
    }
}
