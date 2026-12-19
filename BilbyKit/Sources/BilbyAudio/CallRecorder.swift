import BilbyCore
import BilbyStorage
import Foundation
import os

public actor CallRecorder {
    public enum StartError: Error, Hashable {
        case alreadyStarted
        case notEnoughSpace(available: Int64)
        case microphoneDenied
        case stopped
    }

    private enum Phase {
        case idle
        case recording
        case paused(at: TimeInterval)
        case stopped(Recording.StopReason, at: TimeInterval)
    }

    private struct Session {
        let meeting: UUID
        let clock: RecordingClock
        let clickedAt: TimeInterval
        let system: SystemTrack
    }

    static let publishInterval: Duration = .milliseconds(50)
    static let housekeepingInterval: TimeInterval = 2
    static let callLookupInterval: TimeInterval = 2

    public nonisolated let statuses: AsyncStream<CallStatus>
    private let publisher: AsyncStream<CallStatus>.Continuation
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "recorder")
    private let store: MeetingStore
    private let devices: CallDevices

    private var phase = Phase.idle
    private var session: Session?
    private var folderLock: FolderLock?
    private var microphone: MicrophoneCapture?
    private var microphoneGeneration = 0
    private(set) var microphoneState = MicrophoneState.starting
    private var microphoneName: String?
    private var microphoneLevel: Float?
    private var microphoneChange: CallAlert?
    private var isMuted = false
    private var call: OngoingCall?
    private(set) var callSince: TimeInterval?
    private var system = SystemTrack.Snapshot()
    private var savedHeardNothing = false
    private var sleepAssertion: UInt32?
    private var bytesWritten: Int64 = 0
    private var available: Int64?
    private var builtInSpeakers = false
    private var speakersCheck: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var housekeeper: Task<Void, Never>?
    private var callLookup: Task<Void, Never>?
    private var published: CallStatus?
    private var lastCommand: Task<Void, Never>?
    private(set) var isStopAsked = false

    public init(store: MeetingStore) {
        self.init(store: store, devices: .mac)
    }

    init(store: MeetingStore, devices: CallDevices) {
        self.store = store
        self.devices = devices
        let (statuses, publisher) = AsyncStream.makeStream(of: CallStatus.self, bufferingPolicy: .bufferingNewest(1))
        self.statuses = statuses
        self.publisher = publisher
    }

    deinit {
        ticker?.cancel()
        housekeeper?.cancel()
        callLookup?.cancel()
        if let sleepAssertion { devices.sleep.allowSleep(sleepAssertion) }
        if let session {
            let end = session.clock.seconds(at: devices.timer.reading())
            Task { [system = session.system, folderLock] in
                await system.stop(at: end)
                withExtendedLifetime(folderLock) {}
            }
        }
        publisher.finish()
    }

    @discardableResult
    public func start(title: String, id: UUID = UUID()) async throws -> UUID {
        try await inTurn { try await $0.starting(title: title, id: id) }
    }

    public func pause() async {
        try? await inTurn { await $0.pausing() }
    }

    public func resume() async throws {
        try await inTurn { try await $0.resuming() }
    }

    public func stop(_ reason: Recording.StopReason = .user) async throws {
        isStopAsked = true
        try await inTurn { try await $0.stopping(reason) }
    }

    public nonisolated func mute() async {
        await muting(at: devices.timer.reading())
    }

    public nonisolated func unmute() async {
        await unmuting(at: devices.timer.reading())
    }

    private func inTurn<Value: Sendable>(
        _ work: @escaping @Sendable (isolated CallRecorder) async throws -> Value
    ) async throws -> Value {
        let previous = lastCommand
        let task = Task {
            await previous?.value
            return try await work(self)
        }
        lastCommand = Task { _ = await task.result }
        return try await task.value
    }

    private func starting(title: String, id: UUID) async throws -> UUID {
        guard session == nil else { throw StartError.alreadyStarted }
        let available = try await devices.availableCapacity(await store.root)
        guard available >= RecordingSpace.neededToStart else { throw StartError.notEnoughSpace(available: available) }
        guard await devices.microphoneAccess() else { throw StartError.microphoneDenied }
        guard !isStopAsked else { throw StartError.stopped }
        let reading = devices.timer.reading()
        let clock = RecordingClock(clickedAt: devices.wallClock(), reading: reading)
        let recording = Recording(startedAt: clock.startedAt)
        let meeting = Meeting.recorded(recording, title: title, id: id)
        try await store.create(meeting, recording: recording)
        do {
            folderLock = try FolderLock(store.folder(for: meeting.id), waiting: true)
        } catch {
            logger.error("The recording is not locked: \(logDescription(of: error), privacy: .public)")
        }
        let session = Session(
            meeting: meeting.id, clock: clock, clickedAt: clock.seconds(at: reading),
            system: SystemTrack(
                store: store, meeting: meeting.id, clock: clock, timer: devices.timer,
                silenceGrace: devices.silenceGrace, makeTap: devices.tap))
        self.session = session
        self.available = available
        phase = .recording
        await capture(session)
        publish()
        return session.meeting
    }

    private func pausing() async {
        guard case .recording = phase, let session else { return }
        let reading = devices.timer.reading()
        let time = session.clock.seconds(at: reading)
        phase = .paused(at: time)
        publish()
        stopTimers()
        await halt(session, at: reading) { await $0.pause(at: time) }
        allowSleep()
    }

    private func resuming() async throws {
        guard case .paused(let pausedAt) = phase, let session else { return }
        let back = now(in: session)
        try await store.updateRecording(session.meeting) { try $0.pause(from: pausedAt, to: back) }
        phase = .recording
        await capture(session)
        publish()
    }

    private func stopping(_ reason: Recording.StopReason) async throws {
        guard let session else { return }
        let end: TimeInterval
        let reading = devices.timer.reading()
        switch phase {
        case .idle, .stopped:
            return
        case .paused(let pausedAt):
            end = pausedAt
        case .recording:
            end = session.clock.seconds(at: reading)
        }
        phase = .stopped(reason, at: end)
        publish()
        stopTimers()
        await halt(session, at: reading) { await $0.stop(at: end) }
        allowSleep()
        defer {
            folderLock = nil
            publisher.finish()
        }
        let heardNothing = heardNothingFromTheCall(in: await session.system.snapshot, at: end)
        try await store.updateRecording(session.meeting) {
            $0.stop(reason, at: end)
            $0.heardNothingFromTheCall = heardNothing
        }
    }

    private func muting(at reading: HostTimeReading) {
        isMuted = true
        microphone?.mute(at: reading)
        publish()
    }

    private func unmuting(at reading: HostTimeReading) {
        isMuted = false
        microphone?.unmute(at: reading)
        publish()
    }

    private func halt(
        _ session: Session, at reading: HostTimeReading, system: @Sendable (SystemTrack) async -> Void
    ) async {
        let microphone = self.microphone
        self.microphone = nil
        async let microphoneStopped: Void? = microphone?.stop(at: reading)
        async let systemStopped: Void = system(session.system)
        _ = await (microphoneStopped, systemStopped)
    }

    private func capture(_ session: Session) async {
        sleepAssertion = sleepAssertion ?? devices.sleep.preventSleep()
        if sleepAssertion == nil { logger.error("The Mac may sleep during the recording") }
        let microphone = MicrophoneCapture(
            source: devices.microphone(), timer: devices.timer, store: store, meeting: session.meeting,
            clock: session.clock)
        microphoneGeneration += 1
        let generation = microphoneGeneration
        self.microphone = microphone
        microphoneState = .starting
        microphoneLevel = nil
        Task { [weak self, reports = microphone.reports] in
            for await report in reports {
                await self?.microphoneChanged(to: report, generation: generation)
            }
        }
        Task { [weak self, levels = microphone.levels] in
            for await level in levels {
                await self?.microphoneLevelChanged(to: level, generation: generation)
            }
        }
        if isMuted { microphone.mute() }
        await microphone.start()
        await session.system.start()
        startTimers()
    }

    private func allowSleep() {
        guard let sleepAssertion else { return }
        self.sleepAssertion = nil
        devices.sleep.allowSleep(sleepAssertion)
    }

    private func microphoneChanged(to report: MicrophoneReport, generation: Int) {
        guard generation == microphoneGeneration, let session else { return }
        switch (microphoneState, report.state) {
        case (.interrupted(let since), .recording), (.lost(let since), .recording):
            microphoneChange = .microphoneChanged(
                at: since, interruption: now(in: session) - since, from: microphoneName, to: report.microphone)
        default:
            break
        }
        microphoneState = report.state
        if report.state == .recording || report.microphone != nil { microphoneName = report.microphone }
    }

    private func microphoneLevelChanged(to level: Float, generation: Int) {
        guard generation == microphoneGeneration else { return }
        microphoneLevel = level
    }

    private func startTimers() {
        let timer = devices.timer
        ticker = Task { [weak self] in
            while (try? await timer.sleep(for: CallRecorder.publishInterval)) != nil {
                guard let self, await self.tick() else { return }
            }
        }
        housekeeper = Task { [weak self] in
            while (try? await timer.sleep(for: .seconds(CallRecorder.housekeepingInterval))) != nil {
                guard let self, await self.housekeep() else { return }
            }
        }
        checkSpeakers()
        guard call?.isCertain != true else { return }
        let ongoingCall = devices.ongoingCall
        callLookup = Task { [weak self] in
            repeat {
                let found = await ongoingCall()
                guard let self, await self.keepsLooking(after: found) else { return }
            } while (try? await timer.sleep(for: .seconds(CallRecorder.callLookupInterval))) != nil
        }
    }

    private func stopTimers() {
        ticker?.cancel()
        ticker = nil
        housekeeper?.cancel()
        housekeeper = nil
        callLookup?.cancel()
        callLookup = nil
    }

    private func tick() async -> Bool {
        guard case .recording = phase, let session else { return false }
        system = await session.system.snapshot
        publish()
        await save(heardNothing: heardNothingFromTheCall(in: system, at: now(in: session)), in: session)
        return true
    }

    private func save(heardNothing: Bool, in session: Session) async {
        guard case .recording = phase, heardNothing != savedHeardNothing else { return }
        savedHeardNothing = heardNothing
        do {
            try await store.updateRecording(session.meeting) { recording in
                if !recording.hasStopped { recording.heardNothingFromTheCall = heardNothing }
            }
        } catch {
            logger.error("Silence of the call not saved: \(logDescription(of: error), privacy: .public)")
        }
    }

    private func heardNothingFromTheCall(in system: SystemTrack.Snapshot, at time: TimeInterval) -> Bool {
        guard system.heardNothing, let callSince else { return false }
        return time - callSince >= devices.silenceGrace / .seconds(1)
    }

    private func housekeep() async -> Bool {
        guard case .recording = phase, let session else { return false }
        bytesWritten = store.segmentBytes(for: session.meeting)
        checkSpeakers()
        do {
            available = try await devices.availableCapacity(store.folder(for: session.meeting))
        } catch {
            logger.error("Free space unknown: \(logDescription(of: error), privacy: .public)")
        }
        guard let available, case .recording = phase else { return true }
        let recorded = now(in: session) - session.clickedAt
        guard available < RecordingSpace.stopsBelow(afterRecording: recorded) else { return true }
        logger.notice("Stopping the recording: \(available, privacy: .public) bytes left")
        try? await stop(.lowDisk)
        return false
    }

    private func keepsLooking(after found: OngoingCall?) -> Bool {
        guard case .recording = phase, let session, call?.isCertain != true else { return false }
        guard let found, found.isLikelier(than: call) else { return true }
        call = found
        callSince = callSince ?? now(in: session)
        return !found.isCertain
    }

    private func checkSpeakers() {
        guard speakersCheck == nil else { return }
        speakersCheck = Task { [weak self, builtInSpeakers = devices.builtInSpeakers] in
            let isOn = await builtInSpeakers()
            await self?.speakersChecked(isOn)
        }
    }

    private func speakersChecked(_ isOn: Bool) {
        builtInSpeakers = isOn
        speakersCheck = nil
    }

    private func now(in session: Session) -> TimeInterval {
        session.clock.seconds(at: devices.timer.reading())
    }

    private func publish() {
        guard let session else { return }
        let now = now(in: session)
        let statusPhase: CallStatus.Phase
        let end: TimeInterval
        switch phase {
        case .idle:
            return
        case .recording:
            statusPhase = .recording
            end = now
        case .paused(let at):
            statusPhase = .paused(since: at)
            end = at
        case .stopped(let reason, let at):
            statusPhase = .stopped(reason)
            end = at
        }
        let isRecording = statusPhase == .recording
        let status = CallStatus(
            meeting: session.meeting, phase: statusPhase, duration: max(0, end - session.clickedAt),
            bytesWritten: bytesWritten, availableCapacity: available, microphone: microphoneState,
            isMuted: isMuted, microphoneName: microphoneName,
            microphoneLevel: isRecording && !isMuted && microphoneState == .recording ? microphoneLevel ?? 0 : nil,
            isInCall: call != nil, callApp: call?.app,
            callLevel: isRecording && system.isRecording ? system.level ?? 0 : nil,
            alerts: isRecording ? alerts(at: now, in: session) : [])
        guard status != published else { return }
        published = status
        publisher.yield(status)
    }

    private func alerts(at now: TimeInterval, in session: Session) -> [CallAlert] {
        var alerts: [CallAlert] = []
        if heardNothingFromTheCall(in: system, at: now) { alerts.append(.heardNothingFromTheCall) }
        if let microphoneChange { alerts.append(microphoneChange) }
        if case .lost(let since) = microphoneState { alerts.append(.microphoneLost(since: since)) }
        if builtInSpeakers { alerts.append(.builtInSpeakers) }
        let recorded = now - session.clickedAt
        if let available, available < RecordingSpace.warnsBelow(afterRecording: recorded) {
            alerts.append(
                .lowDisk(
                    available: available,
                    recordingLeft: RecordingSpace.recordingLeft(available: available, afterRecording: recorded)))
        }
        return alerts
    }
}
