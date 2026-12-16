import AppKit
import SwiftUI

struct RecordingView: View {
    let recording: OngoingRecording
    let model: RecordingModel
    let engines: EnginesModel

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
                VStack(spacing: 26) {
                    RecordingStage(recording: recording, model: model)
                    RecordingFacts(recording: recording, engines: engines)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, RecordingSize.stageTop)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ReaderSize.margin)
            .padding(.top, ReaderSize.top)
            .padding(.bottom, ReaderSize.margin)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct RecordingStage: View {
    private enum Part {
        case block
        case button
    }

    let recording: OngoingRecording
    let model: RecordingModel
    @FocusState private var focus: Part?

    var body: some View {
        VStack(spacing: Spacing.space4) {
            VStack(spacing: 10) {
                RecordingState(recording: recording)
                RecordingCounter(recording: recording)
                RecordingSources(recording: recording)
                    .padding(.top, Spacing.space3)
            }
            .contentShape(.rect)
            .focusable(interactions: .edit)
            .focused($focus, equals: .block)
            .focusRing(focus == .block, radius: Radius.panel, offset: 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(RecordingText.state(of: recording))
            VStack(spacing: Spacing.space3) {
                button
                if recording.secondsToResume > 0 {
                    let note = ResumeNote(recording: recording, model: model)
                    if recording.state == .stopped { note } else { note.hidden() }
                }
            }
        }
        .followsPointer(recording.state == .stopped) { model.pointer(isOver: $0, .view) }
        .onChange(of: model.awaitsFocus, initial: true) {
            guard model.awaitsFocus else { return }
            model.awaitsFocus = false
            focus = recording.state == .stopped ? .button : .block
        }
        .onChange(of: recording.state) { before, now in
            if now == .stopped { focus = .button } else if before == .stopped { focus = .block }
        }
    }

    @ViewBuilder private var button: some View {
        if recording.state == .closing {
            ClosingNote()
                .frame(height: ControlHeight.large)
        } else {
            StopButton(model: model, recording: recording, size: .large, minWidth: RecordingSize.stopButton)
                .keyboardShortcut(recording.state == .recording ? KeyboardShortcut(".") : .defaultAction)
                .focused($focus, equals: .button)
        }
    }
}

private struct ResumeNote: View {
    let recording: OngoingRecording
    let model: RecordingModel

    var body: some View {
        VStack(spacing: 3) {
            Text(
                model.transcribesAfterwards
                    ? "The transcription starts in \(recording.secondsToResume) s."
                    : "You can still resume for \(recording.secondsToResume) s.", bundle: .module
            )
            .textStyle(.body)
            .monospacedDigit()
            .foregroundStyle(Color(.text2))
            .accessibilityAddTraits(.updatesFrequently)
            if model.transcribesAfterwards {
                Button(action: model.keepWithoutTranscribing) {
                    Text("Keep Without Transcribing", bundle: .module)
                }
                .buttonStyle(.bilbyLink(.inText))
            }
        }
    }
}

private struct RecordingState: View {
    let recording: OngoingRecording

    private var name: Text {
        if recording.state != .recording { return Text(RecordingText.state(of: recording)) }
        return recording.isOpening ? Text("Starting…", bundle: .module) : Text("Recording", bundle: .module)
    }

    var body: some View {
        HStack(spacing: 7) {
            RecordingMark(recording: recording)
                .accessibilityHidden(true)
            name
                .textStyle(.strong)
                .foregroundStyle(Color(.text))
        }
    }
}

struct RecordingMark: View {
    let recording: OngoingRecording

    var body: some View {
        Group {
            if recording.state == .recording {
                Circle()
                    .fill(recording.isOpening ? Color(.text3) : Color(.record))
            } else {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(.text3))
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
            .foregroundStyle(recording.state == .recording ? Color(.text) : Color(.text2))
            .accessibilityLabel(Text("Length", bundle: .module))
            .accessibilityValue(Wording.spokenLength(Double(recording.seconds)))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct RecordingSources: View {
    let recording: OngoingRecording

    private var isStopped: Bool { recording.state != .recording }

    var body: some View {
        let voice = RecordingText.voice(recording.voice, call: recording.call)
        let call = RecordingText.call(recording.call, isOpening: recording.isOpening)
        HStack(alignment: .top, spacing: 30) {
            RecordingSource(
                name: voice.name, source: voice.source, isMissing: isVoiceLost, alignment: .trailing,
                isDimmed: isStopped)
            RecordingEars(recording: recording)
                .opacity(isStopped ? 0.55 : 1)
            RecordingSource(
                name: call.name, source: call.source, alignment: .leading, isDimmed: isStopped)
        }
        .frame(minHeight: RecordingSize.sources, alignment: .top)
    }

    private var isVoiceLost: Bool {
        if case .lost = recording.voice { true } else { false }
    }
}

private struct RecordingEars: View {
    let recording: OngoingRecording

    var body: some View {
        Ears(
            voice: recording.levels.voice, call: recording.levels.call, size: .recording,
            isInCall: recording.call != .none
        )
        .accessibilityHidden(recording.state != .recording)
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

private struct ClosingNote: View {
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
                row(Text("Next", bundle: .module), RecordingText.next(engines, for: recording))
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
