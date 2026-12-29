import AppKit
import BilbyAudio
import BilbyCore
import BilbyEngines
import BilbyStorage
import Observation
import os

protocol CallRecording: Sendable {
    var statuses: AsyncStream<CallStatus> { get }
    func start(title: String, id: UUID) async throws -> UUID
    func stop(_ reason: Recording.StopReason) async throws
    func mute() async
    func unmute() async
}

extension CallRecorder: CallRecording {}

struct RecordingTools: Sendable {
    var recorder: @Sendable (MeetingStore) -> any CallRecording = { CallRecorder(store: $0) }
    var callApp: @Sendable () async -> CallApp? = { await AudioProcesses.ongoingCall()?.app }
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var microphones: @Sendable () -> AsyncStream<InputDevice> = { InputDevice.changes() }
    var freeSpace: @Sendable (MeetingStore) async -> Int64? = { try? await ImportantUsage.capacity(at: $0.root) }
}

@MainActor
@Observable
public final class RecordingModel {
    private struct Session {
        let recording: OngoingRecording
        let recorder: any CallRecording
        let pressedAt: ContinuousClock.Instant
        var isSent = true
    }

    static let secondPress = Duration.milliseconds(400)
    static let pressAfterTheEnd = Duration.seconds(1)

    var spaceLeft: Int64?
    let permissions: RecordingPermissions
    let readiness: RecordingReadiness
    private let meetings: MeetingsModel
    private let tools: RecordingTools
    private var session: Session?
    private var endedAt: ContinuousClock.Instant?
    @ObservationIgnored private var muting: Task<Void, Never>?
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "recording")

    init(
        meetings: MeetingsModel, permissions: RecordingPermissions = RecordingPermissions(),
        tools: RecordingTools = RecordingTools()
    ) {
        self.meetings = meetings
        self.permissions = permissions
        self.tools = tools
        readiness = RecordingReadiness(tools: tools)
    }

    var current: OngoingRecording? { session?.recording }

    var isSettingUp: Bool { current == nil && meetings.isRecordingInFront }

    var canStop: Bool { current?.isStopping == false }

    var canMute: Bool { canStop && current?.isVoiceLost == false }

    var awaitsFocus: Bool {
        get { meetings.recordingAwaitsFocus }
        set { meetings.recordingAwaitsFocus = newValue }
    }

    var isShown: Bool { current != nil && meetings.isRecordingInFront }

    var isReady: Bool { current == nil && meetings.showsNoMeeting }

    var isOfferedInTheList: Bool { current == nil && !isReady }

    func record() {
        guard current == nil else { return meetings.showRecording() }
        switch permissions.microphone {
        case .granted where permissions.hasAskedForCallAudio:
            start()
        case .granted, .notAsked, .denied:
            meetings.showRecording()
        case nil:
            Task {
                await permissions.refresh()
                record()
            }
        }
    }

    func open() {
        meetings.showRecording()
    }

    func giveFocusBack() {
        if isShown { awaitsFocus = true }
    }

    func readFreeSpace() async {
        await readiness.readFreeSpace(for: meetings.store)
    }

    func startFromSetup() {
        if current == nil, permissions.microphone == .granted { start() }
    }

    func stop(orElse cancel: () -> Void) {
        if isShown {
            stop()
        } else if endedAt.map({ $0.duration(to: tools.now()) >= Self.pressAfterTheEnd }) ?? true {
            cancel()
        }
    }

    func stop() {
        guard let session, session.pressedAt.duration(to: tools.now()) >= Self.secondPress else { return }
        close(session)
    }

    func toggleMute() {
        guard canMute, let session else { return }
        let mutes = !session.recording.isMuted
        if mutes { session.recording.mute() } else { session.recording.unmute() }
        if mutes { meetings.announce(RecordingText.muted(in: session.recording), .high) }
        muting = Task { [previous = muting, recorder = session.recorder] in
            await previous?.value
            if mutes { await recorder.mute() } else { await recorder.unmute() }
        }
    }

    func stopForQuitting() {
        session?.isSent = false
        if let session { close(session) }
    }

    private func close(_ session: Session) {
        guard !session.recording.isStopping else { return }
        showStopped(session.recording, .user)
        Task {
            do {
                try await session.recorder.stop(.user)
            } catch {
                logger.error("Recording not closed: \(error)")
            }
        }
    }

    private func showStopped(_ recording: OngoingRecording, _ reason: Recording.StopReason) {
        guard !recording.isStopping else { return }
        recording.stop(reason)
        let length = Wording.spokenLength(Double(recording.seconds))
        meetings.announce(
            reason == .lowDisk ? RecordingText.stoppedForSpace : localized("Recording stopped after \(length)"), .high)
    }

    private func follow(_ recording: OngoingRecording, _ statuses: AsyncStream<CallStatus>) async {
        var episodes = AlertEpisodes()
        for await status in statuses {
            recording.show(status)
            if case .stopped(let reason) = status.phase { showStopped(recording, reason) }
            if recording.voiceCameBack(in: status) {
                meetings.announce(localized("Your voice is being recorded again"), .high)
            }
            for alert in episodes.starting(in: recording.alerts, at: status.duration) { tell(alert, of: recording) }
        }
    }

    private func tell(_ alert: RecordingAlert, of recording: OngoingRecording) {
        meetings.announce(RecordingText.title(of: alert), alert.kind.isSerious ? .high : .medium)
        if let text = RecordingText.notice(of: alert, in: recording) {
            notify(text, about: .alert(alert.kind), of: recording)
        }
    }

    private func notify(
        _ text: String, about subject: Notice.Subject, of recording: OngoingRecording, showsInFront: Bool = false
    ) {
        meetings.notices.tell(
            Notice(
                subject: subject, meetingID: recording.id, title: recording.title, body: text,
                showsInFront: showsInFront))
    }

    private func start() {
        let recording = OngoingRecording(startedAt: .now)
        let recorder = tools.recorder(meetings.store)
        let startedFromSetup = meetings.showsRecording
        session = Session(recording: recording, recorder: recorder, pressedAt: tools.now())
        meetings.startsRecording(recording.id)
        meetings.showRecording()
        let firstTitle = recording.title
        let naming = Task { await name(recording) }
        Task {
            let following = Task { await follow(recording, recorder.statuses) }
            do {
                _ = try await recorder.start(title: firstTitle, id: recording.id)
            } catch {
                following.cancel()
                return didNotStart(error, returnsToSetup: startedFromSetup)
            }
            permissions.callAudioWasAsked()
            if !recording.isStopping { meetings.announce(localized("Recording started"), .high) }
            Task {
                await naming.value
                guard current === recording, recording.title != firstTitle else { return }
                meetings.saveTitle(recording.title, of: recording.id, revertingTo: firstTitle)
            }
            await following.value
            finish(recording)
        }
    }

    private func name(_ recording: OngoingRecording) async {
        guard let app = await tools.callApp(), current === recording, !recording.isStopping else { return }
        recording.name(after: app)
    }

    private func finish(_ recording: OngoingRecording) {
        let wasInFront = isShown
        let isQuitting = session?.isSent != true
        if recording.stopReason == .lowDisk {
            notify(RecordingText.stoppedForSpace, about: .stoppedForSpace, of: recording, showsInFront: !wasInFront)
        }
        session = nil
        endedAt = tools.now()
        meetings.finish(recording.meeting, with: isQuitting ? nil : meetings.engines.defaultEngine?.id)
        if !isQuitting, recording.stopReason == .user { meetings.notices.ask() }
        if wasInFront {
            meetings.reveal(recording.id)
        } else if meetings.showsRecording {
            meetings.open(recording.id)
        }
    }

    private func didNotStart(_ error: any Error, returnsToSetup: Bool) {
        logger.error("Recording not started: \(error)")
        session = nil
        endedAt = tools.now()
        meetings.recordingDidNotStart()
        if case CallRecorder.StartError.microphoneDenied = error {
            permissions.microphoneWasRefused()
            return meetings.showRecording()
        }
        if !returnsToSetup { meetings.closeRecording() }
        switch error {
        case CallRecorder.StartError.stopped: break
        case CallRecorder.StartError.notEnoughSpace(let available): spaceLeft = available
        default: meetings.failure = localized("Bilby couldn’t start recording: \(error.localizedDescription)")
        }
    }
}
