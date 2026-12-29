import AppKit
import BilbyAudio
import BilbyEngines
import SwiftUI

struct RecordingView: View {
    let recording: OngoingRecording?
    let model: RecordingModel
    let meetings: MeetingsModel
    let navigation: AppNavigation
    let isListShown: Bool
    @State private var isShort = false

    private var date: String? {
        recording.map {
            "\(Wording.capitalized(Wording.day($0.startedAt, now: .now))) · \(Wording.time($0.startedAt))"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(recording?.title ?? localized("Record a call"))
                    .textStyle(.title)
                    .foregroundStyle(Color(.text))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 6)
                Text(date ?? " ")
                    .textStyle(.body)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text2))
                    .accessibilityHidden(date == nil)
                VStack(alignment: .leading, spacing: isShort ? Spacing.space3 : RecordingSize.gap) {
                    RecordingStage(recording: recording, model: model)
                        .padding(.horizontal, -RecordingSize.stageOutset)
                    if let recording {
                        RecordingAlertCard(recording: recording, giveFocusBack: model.giveFocusBack)
                            .padding(.leading, -RecordingSize.stageOutset)
                        RecordingFacts(recording: recording, engines: meetings.engines)
                    } else {
                        ReadyFacts(model: model, meetings: meetings, navigation: navigation, isListShown: isListShown)
                    }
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
    let recording: OngoingRecording?
    let model: RecordingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.space4) {
                VStack(alignment: .leading, spacing: Spacing.space2) {
                    RecordingState(recording: recording)
                    RecordingCounter(recording: recording)
                }
                Spacer(minLength: 0)
                if let recording {
                    StopSlot(recording: recording, model: model)
                } else {
                    RecordButton(model: model)
                }
            }
            RecordingWave(recording: recording)
                .padding(.top, RecordingSize.waveTop)
            Group {
                if let recording {
                    RecordingSources(recording: recording, model: model)
                } else {
                    ReadySources(readiness: model.readiness)
                }
            }
            .padding(.top, RecordingSize.sourcesTop)
        }
        .padding(.top, RecordingSize.stageTop)
        .padding(.horizontal, RecordingSize.stageSide)
        .padding(.bottom, RecordingSize.stageBottom)
        .background {
            StageMaterial()
            if let recording { StageFocus(recording: recording, model: model) }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct StageFocus: View {
    let recording: OngoingRecording
    let model: RecordingModel
    @FocusState private var isFocused: Bool

    var body: some View {
        Color.clear
            .contentShape(.rect)
            .focusable(interactions: .edit)
            .focused($isFocused)
            .accessibilityElement()
            .accessibilityLabel(RecordingText.state(of: recording))
            .accessibilitySortPriority(1)
            .focusRing(isFocused, radius: Radius.stage, offset: 3)
            .onChange(of: model.awaitsFocus, initial: true) {
                guard model.awaitsFocus else { return }
                model.awaitsFocus = false
                isFocused = true
            }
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
                    StageButtonLabel(stops: true)
                }
                .buttonStyle(StageButtonStyle(kind: .stop))
                .keyboardShortcut(".")
                .help(Text("Stop Recording", bundle: .module))
            }
        }
        .frame(height: ControlHeight.stop)
    }
}

private struct RecordButton: View {
    let model: RecordingModel

    var body: some View {
        Button {
            if !NSApp.currentEvent.isKeyRepeat, !NSApp.currentEvent.isSecondClick { model.record() }
        } label: {
            StageButtonLabel(stops: false)
        }
        .buttonStyle(StageButtonStyle(kind: .record))
        .help(Text("New recording (⌘N)", bundle: .module))
    }
}

private struct StageButtonLabel: View {
    let stops: Bool

    var body: some View {
        ZStack {
            label(Text("Record", bundle: .module)) { Circle().fill(Color(.record)) }
                .opacity(stops ? 0 : 1)
                .accessibilityHidden(stops)
            label(Text("Stop", bundle: .module)) { RoundedRectangle(cornerRadius: 2.5) }
                .opacity(stops ? 1 : 0)
                .accessibilityHidden(!stops)
        }
    }

    private func label(_ name: Text, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 9) {
            mark()
                .frame(width: RecordingSize.buttonMark, height: RecordingSize.buttonMark)
            name
        }
        .textStyle(.strong)
        .lineLimit(1)
        .fixedSize()
    }
}

private struct RecordingState: View {
    let recording: OngoingRecording?

    private var name: Text {
        guard let recording else { return Text("Ready", bundle: .module) }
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
        .accessibilityHidden(recording != nil)
    }
}

struct StageMark: View {
    let recording: OngoingRecording?

    var body: some View {
        Group {
            if recording == nil {
                Circle()
                    .strokeBorder(Color(.onStage2), lineWidth: 1.5)
            } else if recording?.isStopping == true {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(.onStage2))
            } else if recording?.isOpening == true {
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

private struct RecordingCounter: View {
    let recording: OngoingRecording?

    private var seconds: Int { recording?.seconds ?? 0 }

    var body: some View {
        Text(Wording.counter(seconds))
            .textStyle(.counter)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(recording?.isStopping == false ? Color(.onStage) : Color(.onStage2))
            .accessibilityLabel(Text("Length", bundle: .module))
            .accessibilityValue(Wording.spokenLength(Double(seconds)))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityHidden(recording == nil)
    }
}

private struct RecordingWave: View {
    let recording: OngoingRecording?

    private var isStopping: Bool { recording?.isStopping == true }

    var body: some View {
        Wave(
            history: recording?.wave ?? WaveHistory(), isInCall: recording?.call != OngoingRecording.Call.none,
            isVoiceMuted: recording?.isMuted == true, isAtRest: recording == nil
        )
        .opacity(isStopping ? 0.55 : 1)
        .accessibilityHidden(isStopping || recording == nil)
    }
}

private struct RecordingSources: View {
    let recording: OngoingRecording
    let model: RecordingModel

    var body: some View {
        let voice = RecordingText.voice(in: recording)
        let call = RecordingText.call(
            recording.call, isOpening: recording.isOpening, hasHeardNothing: recording.hasHeardNothing)
        SourcesRow {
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
        } call: {
            RecordingSource(
                name: call.name, source: call.source, swatch: .waveCall,
                state: recording.hasHeardNothing ? .unheard : .heard, isDimmed: recording.isStopping
            )
        }
    }
}

private struct ReadySources: View {
    let readiness: RecordingReadiness

    var body: some View {
        let voice = RecordingText.voice(through: readiness.microphone)
        let call = RecordingText.call(.unnamed, isOpening: true, hasHeardNothing: false)
        SourcesRow {
            RecordingSource(
                name: voice.name, source: voice.source, swatch: .waveCall,
                state: readiness.microphone == .missing ? .missing : .heard)
        } call: {
            RecordingSource(name: call.name, source: call.source, swatch: .waveCall)
        }
        .task { await readiness.followTheMicrophone() }
    }
}

private struct SourcesRow<Voice: View, Call: View>: View {
    @ViewBuilder let voice: Voice
    @ViewBuilder let call: Call

    var body: some View {
        HStack(alignment: .top, spacing: RecordingSize.sourcesGap) {
            voice
                .frame(maxWidth: .infinity, alignment: .leading)
            call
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
    var state = State.heard
    var isDimmed = false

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
                Text(source.isEmpty ? " " : source)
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
        StageFacts(
            disk: RecordingText.disk(recording.disk), next: RecordingText.next(engines, call: recording.call))
    }
}

private struct ReadyFacts: View {
    let model: RecordingModel
    let meetings: MeetingsModel
    let navigation: AppNavigation
    let isListShown: Bool

    private var engines: EnginesModel { meetings.engines }

    private var invitesToDrop: Bool {
        meetings.isLoaded && engines.isLoaded && !(meetings.hasNoMeetings && isListShown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RecordingSize.dropGap) {
            StageFacts(
                disk: RecordingText.free(model.readiness.freeSpace), next: RecordingText.nextWhenReady(engines),
                addEngine: RecordingText.lacksAnEngine(engines) ? { navigation.addEngine() } : nil,
                canAddEngine: !engines.settings.isReadOnly)
            if invitesToDrop {
                Text("Or drag an audio or video file into the window.", bundle: .module)
                    .textStyle(.body)
                    .foregroundStyle(Color(.text3))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await model.readFreeSpace() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.readFreeSpace() }
        }
    }
}

private struct StageFacts: View {
    let disk: String
    let next: String
    var addEngine: (() -> Void)?
    var canAddEngine = true

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: Spacing.space4, verticalSpacing: 6) {
            GridRow {
                name(Text("On your Mac", bundle: .module))
                fact(disk)
            }
            GridRow {
                name(Text("Next", bundle: .module))
                VStack(alignment: .leading, spacing: 3) {
                    fact(next)
                    if let addEngine {
                        Button(action: addEngine) { Text("Add an Engine…", bundle: .module) }
                            .buttonStyle(.bilbyLink)
                            .disabled(!canAddEngine)
                    }
                }
            }
        }
        .textStyle(.body)
    }

    private func name(_ name: Text) -> some View {
        name
            .foregroundStyle(Color(.text2))
            .fixedSize()
    }

    private func fact(_ fact: String) -> some View {
        Text(fact.isEmpty ? " " : fact)
            .monospacedDigit()
            .foregroundStyle(Color(.text))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
