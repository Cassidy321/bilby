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
                VStack(alignment: .leading, spacing: isShort ? Spacing.space3 : RecordingSize.gap) {
                    RecordingStage(recording: recording, model: model)
                        .padding(.horizontal, -RecordingSize.stageOutset)
                    RecordingAlertCard(recording: recording, giveFocusBack: model.giveFocusBack)
                        .padding(.leading, -RecordingSize.stageOutset)
                    RecordingFacts(recording: recording, engines: engines)
                }
                .padding(.top, isShort ? Spacing.space3 : RecordingSize.gap)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ReaderSize.margin)
            .padding(.top, ReaderSize.top)
            .padding(.bottom, ReaderSize.bottom)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.space4) {
                VStack(alignment: .leading, spacing: Spacing.space2) {
                    RecordingState(recording: recording)
                    RecordingCounter(recording: recording)
                }
                Spacer(minLength: 0)
                StopSlot(recording: recording, model: model)
            }
            RecordingWave(recording: recording)
                .padding(.top, RecordingSize.waveTop)
            RecordingSources(recording: recording, model: model)
                .padding(.top, RecordingSize.sourcesTop)
        }
        .padding(.top, RecordingSize.stageTop)
        .padding(.horizontal, RecordingSize.stageSide)
        .padding(.bottom, RecordingSize.stageBottom)
        .background {
            StageMaterial()
            Color.clear
                .contentShape(.rect)
                .focusable(interactions: .edit)
                .focused($isFocused)
                .accessibilityElement()
                .accessibilityLabel(RecordingText.state(of: recording))
                .accessibilitySortPriority(1)
        }
        .focusRing(isFocused, radius: Radius.stage, offset: 3)
        .onChange(of: model.awaitsFocus, initial: true) {
            guard model.awaitsFocus else { return }
            model.awaitsFocus = false
            isFocused = true
        }
        .accessibilityElement(children: .contain)
    }
}

private struct StageMaterial: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.stage, style: .continuous)
        shape
            .fill(
                EllipticalGradient(
                    colors: [Color(.stageRaised), Color(.stage)], center: UnitPoint(x: 0.5, y: -0.1),
                    endRadiusFraction: RecordingSize.glowReach)
            )
            .overlay { shape.strokeBorder(Color(.stageSeparator)) }
            .shadow(color: Color(.stage).opacity(0.2), radius: 20, y: 16)
            .accessibilityHidden(true)
    }
}

private struct StopSlot: View {
    let recording: OngoingRecording
    let model: RecordingModel

    var body: some View {
        Group {
            if recording.isStopping {
                StoppingNote()
            } else {
                Button {
                    if !NSApp.currentEvent.isKeyRepeat { model.stop() }
                } label: {
                    HStack(spacing: 9) {
                        RoundedRectangle(cornerRadius: 2.5)
                            .frame(width: RecordingSize.stopSquare, height: RecordingSize.stopSquare)
                        Text("Stop", bundle: .module)
                    }
                    .textStyle(.strong)
                    .lineLimit(1)
                    .fixedSize()
                }
                .buttonStyle(StageButtonStyle(kind: .stop))
                .keyboardShortcut(".")
                .help(Text("Stop Recording", bundle: .module))
            }
        }
        .frame(height: ControlHeight.stop)
    }
}

private struct RecordingState: View {
    let recording: OngoingRecording

    private var name: Text {
        if recording.isStopping { return Text(RecordingText.state(of: recording)) }
        return recording.isOpening ? Text("Starting…", bundle: .module) : Text("Recording", bundle: .module)
    }

    var body: some View {
        HStack(spacing: 9) {
            StageMark(recording: recording)
            name
                .textStyle(.smallStrong)
                .foregroundStyle(Color(.onStage2))
        }
        .accessibilityHidden(true)
    }
}

private struct StageMark: View {
    let recording: OngoingRecording

    var body: some View {
        Group {
            if recording.isStopping {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(.onStage2))
            } else if recording.isOpening {
                Circle()
                    .fill(Color(.onStage2))
            } else {
                Circle()
                    .fill(Color(.record))
                    .background {
                        Circle()
                            .fill(Color(.record).opacity(0.24))
                            .padding(-3)
                    }
            }
        }
        .frame(width: RecordingSize.stageDot, height: RecordingSize.stageDot)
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
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(recording.isStopping ? Color(.onStage2) : Color(.onStage))
            .accessibilityLabel(Text("Length", bundle: .module))
            .accessibilityValue(Wording.spokenLength(Double(recording.seconds)))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct RecordingWave: View {
    let recording: OngoingRecording

    var body: some View {
        Wave(history: recording.wave, isInCall: recording.call != .none, isVoiceMuted: recording.isMuted)
            .opacity(recording.isStopping ? 0.55 : 1)
            .accessibilityHidden(recording.isStopping)
    }
}

private struct RecordingSources: View {
    let recording: OngoingRecording
    let model: RecordingModel

    var body: some View {
        let voice = RecordingText.voice(in: recording)
        let call = RecordingText.call(
            recording.call, isOpening: recording.isOpening, hasHeardNothing: recording.hasHeardNothing)
        HStack(alignment: .top, spacing: RecordingSize.sourcesGap) {
            VStack(alignment: .leading, spacing: 9) {
                RecordingSource(
                    name: voice.name, source: voice.source, swatch: .saffron,
                    state: recording.isVoiceLost ? .missing : recording.isMuted ? .muted : .heard,
                    isDimmed: recording.isStopping)
                if model.canMute {
                    MuteButton(isMuted: recording.isMuted, model: model)
                        .padding(.leading, RecordingSize.swatch + RecordingSize.swatchGap)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RecordingSource(
                name: call.name, source: call.source, swatch: .waveCall,
                state: recording.hasHeardNothing ? .unheard : .heard, isDimmed: recording.isStopping
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, RecordingSize.sourcesInset)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(.stageSeparator))
                .frame(height: 1)
                .accessibilityHidden(true)
        }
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
                Icon(isMuted ? .microphoneOff : .microphone, side: IconSize.regular)
                isMuted ? Text("Unmute my voice", bundle: .module) : Text("Mute my voice", bundle: .module)
            }
            .textStyle(.smallControl)
            .lineLimit(1)
            .fixedSize()
        }
        .buttonStyle(StageButtonStyle(kind: .outlined))
        .focused($isFocused)
        .help(
            isMuted ? Text("Unmute my voice (⇧⌘M)", bundle: .module) : Text("Mute my voice (⇧⌘M)", bundle: .module)
        )
        .onDisappear {
            if isFocused { model.giveFocusBack() }
        }
    }
}

private struct RecordingSource: View {
    enum State {
        case heard
        case missing
        case muted
        case unheard
    }

    let name: String
    let source: String
    let swatch: ColorResource
    let state: State
    let isDimmed: Bool

    private var ink: Color {
        switch state {
        case .missing: Color(.stageDanger)
        case .unheard: Color(.stageWarn)
        case .heard, .muted: isDimmed ? Color(.onStage2) : Color(.onStage)
        }
    }

    private var isRing: Bool { state == .missing || state == .muted }

    private var glows: Bool { swatch == .saffron && state == .heard && !isDimmed }

    var body: some View {
        HStack(alignment: .top, spacing: RecordingSize.swatchGap) {
            Group {
                if isRing {
                    Circle().strokeBorder(Color(state == .missing ? .stageDanger : .onStage2), lineWidth: 1.5)
                } else {
                    Circle()
                        .fill(Color(swatch))
                        .shadow(color: glows ? Color(.saffron).opacity(0.55) : .clear, radius: 4)
                }
            }
            .frame(width: RecordingSize.swatch, height: RecordingSize.swatch)
            .padding(.top, 4)
            .opacity(isDimmed ? 0.55 : 1)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .textStyle(.strong)
                    .foregroundStyle(ink)
                Text(source)
                    .textStyle(.small)
                    .lineSpacing(2)
                    .foregroundStyle(Color(.onStage2))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StoppingNote: View {
    @State private var isLong = false

    var body: some View {
        HStack(spacing: 6) {
            Spinner(track: .stageSeparator, ink: .onStage2)
            Text("Saving the audio…", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(.onStage2))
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
        Grid(alignment: .topLeading, horizontalSpacing: Spacing.space4, verticalSpacing: 6) {
            row(Text("On your Mac", bundle: .module), RecordingText.disk(recording.disk))
            row(Text("Next", bundle: .module), RecordingText.next(engines, call: recording.call))
        }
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
