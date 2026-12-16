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
    func pause() async
    func resume() async throws
    func stop(_ reason: Recording.StopReason) async throws
}

extension CallRecorder: CallRecording {}

struct RecordingTools: Sendable {
    var recorder: @Sendable (MeetingStore) -> any CallRecording = { CallRecorder(store: $0) }
    var callApp: @Sendable () async -> CallApp? = { await AudioProcesses.ongoingCall()?.app }
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

@MainActor
@Observable
public final class RecordingModel {
    private final class Session {
        let recording: OngoingRecording
        let recorder: any CallRecording
        var pressedAt: ContinuousClock.Instant
        var hasStarted = false
        var countdown: Countdown?
        private var lastCommand: Task<Void, Never>?

        init(recording: OngoingRecording, recorder: any CallRecording, pressedAt: ContinuousClock.Instant) {
            self.recording = recording
            self.recorder = recorder
            self.pressedAt = pressedAt
        }

        func command(_ work: @escaping @MainActor (any CallRecording) async -> Void) {
            let previous = lastCommand
            lastCommand = Task { [recorder] in
                await previous?.value
                await work(recorder)
            }
        }
    }

    enum PointerPlace {
        case view
        case band
    }

    static let timeToResume = Duration.seconds(15)
    static let secondPress = Duration.milliseconds(400)
    static let pressAfterTheEnd = Duration.seconds(1)

    var spaceLeft: Int64?
    let permissions: RecordingPermissions
    private let meetings: MeetingsModel
    private let tools: RecordingTools
    private var session: Session?
    private var endedAt: ContinuousClock.Instant?
    @ObservationIgnored private var pointer: Set<PointerPlace> = []
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "recording")

    init(
        meetings: MeetingsModel, permissions: RecordingPermissions = RecordingPermissions(),
        tools: RecordingTools = RecordingTools()
    ) {
        self.meetings = meetings
        self.permissions = permissions
        self.tools = tools
    }

    var current: OngoingRecording? { session?.recording }

    var isSettingUp: Bool { current == nil && meetings.isRecordingInFront }

    var transcribesAfterwards: Bool { meetings.engines.defaultEngine != nil }

    var canStop: Bool { current?.state == .recording }

    var canResume: Bool { current?.state == .stopped }

    var canKeepWithoutTranscribing: Bool { canResume && transcribesAfterwards }

    var awaitsFocus: Bool {
        get { meetings.recordingAwaitsFocus }
        set { meetings.recordingAwaitsFocus = newValue }
    }

    var isShown: Bool { current != nil && meetings.isRecordingInFront }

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
        guard let session, session.recording.state == .recording, isNewPress(in: session) else { return }
        guard session.hasStarted else { return close(session) }
        session.recording.stop()
        session.command { await $0.pause() }
        pointer = []
        session.countdown = Countdown(
            of: Self.timeToResume, tools: tools,
            show: { [recording = session.recording] in recording.secondsToResume = $0 },
            end: { [weak self, weak session] in
                if let session { self?.close(session) }
            })
        announceStop(of: session.recording)
    }

    func resume() {
        guard let session, session.recording.state == .stopped, isNewPress(in: session) else { return }
        session.countdown?.cancel()
        session.recording.resume()
        session.command { [weak self, recording = session.recording] recorder in
            do {
                try await recorder.resume()
                if recording.state == .recording { self?.meetings.announce(localized("Recording resumed"), .high) }
            } catch {
                self?.didNotResume(recording, error)
            }
        }
    }

    func keepWithoutTranscribing() {
        guard let session, session.recording.state != .recording else { return }
        session.recording.isSent = false
        close(session)
        meetings.announce(localized("Recording kept, without a transcript"), .high)
    }

    func end(sending: Bool) {
        guard let session else { return }
        if !sending { session.recording.isSent = false }
        close(session)
    }

    func pointer(isOver: Bool, _ place: PointerPlace) {
        if isOver { pointer.insert(place) } else { pointer.remove(place) }
        guard canResume, let countdown = session?.countdown else { return }
        if pointer.isEmpty { countdown.run() } else { countdown.hold() }
    }

    private func isNewPress(in session: Session) -> Bool {
        let now = tools.now()
        guard session.pressedAt.duration(to: now) >= Self.secondPress else { return false }
        session.pressedAt = now
        return true
    }

    private func close(_ session: Session) {
        guard session.recording.state != .closing else { return }
        showClosed(session)
        session.command { [logger] recorder in
            do {
                try await recorder.stop(.user)
            } catch {
                logger.error("Recording not closed: \(error)")
            }
        }
    }

    private func showClosed(_ session: Session) {
        let recording = session.recording
        guard recording.state != .closing else { return }
        session.countdown?.cancel()
        let wasRecording = recording.state == .recording
        recording.close()
        if wasRecording { announceStop(of: recording) }
    }

    private func announceStop(of recording: OngoingRecording) {
        let length = Wording.spokenLength(Double(recording.seconds))
        guard recording.state == .stopped, transcribesAfterwards else {
            return meetings.announce(localized("Recording stopped after \(length)"), .high)
        }
        let timeToResume = Wording.spokenLength(Self.timeToResume / .seconds(1))
        meetings.announce(
            localized("Recording stopped after \(length). The transcription starts in \(timeToResume)"), .high)
    }

    private func didNotResume(_ recording: OngoingRecording, _ error: any Error) {
        logger.error("Recording not resumed: \(error)")
        guard let session, session.recording === recording else { return }
        meetings.failure = localized(
            "Bilby couldn’t resume recording, but kept the audio: \(error.localizedDescription)")
        close(session)
    }

    private func follow(_ session: Session) async {
        for await status in session.recorder.statuses {
            session.hasStarted = true
            session.recording.show(status)
            if case .stopped = status.phase { showClosed(session) }
        }
    }

    private func start() {
        let recording = OngoingRecording(startedAt: .now)
        let recorder = tools.recorder(meetings.store)
        let startedFromSetup = meetings.showsRecording
        let session = Session(recording: recording, recorder: recorder, pressedAt: tools.now())
        self.session = session
        meetings.startsRecording(recording.id)
        meetings.showRecording()
        let firstTitle = recording.title
        let naming = Task { await name(recording) }
        Task {
            let following = Task { await follow(session) }
            do {
                _ = try await recorder.start(title: firstTitle, id: recording.id)
            } catch {
                following.cancel()
                return didNotStart(error, returnsToSetup: startedFromSetup)
            }
            permissions.callAudioWasAsked()
            if recording.state == .recording { meetings.announce(localized("Recording started"), .high) }
            Task {
                await naming.value
                guard current === recording, recording.title != firstTitle else { return }
                meetings.saveTitle(recording.title, of: recording.id, revertingTo: firstTitle)
            }
            await following.value
            finish(session)
        }
    }

    private func name(_ recording: OngoingRecording) async {
        guard let app = await tools.callApp(), current === recording, recording.state == .recording else { return }
        recording.name(after: app)
    }

    private func finish(_ session: Session) {
        let recording = session.recording
        let wasInFront = isShown
        let engine = session.recording.isSent ? meetings.engines.defaultEngine : nil
        session.countdown?.cancel()
        self.session = nil
        endedAt = tools.now()
        meetings.finish(recording.meeting, with: engine?.id)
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
