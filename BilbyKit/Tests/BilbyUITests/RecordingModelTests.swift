import BilbyCore
import BilbyEngines
import BilbyTestSupport
import Foundation
import Observation
import Testing
import os

@testable import BilbyAudio
@testable import BilbyStorage
@testable import BilbyUI

private final class FakeRecorder: CallRecording {
    private struct State {
        var isHeld = false
        var failure: (any Error)?
        var starts: [String] = []
        var stops = 0
        var meeting: UUID?
        var stopIsHeld = false
        var isStarting = false
    }

    let statuses: AsyncStream<CallStatus>
    private let publisher: AsyncStream<CallStatus>.Continuation
    private let store: MeetingStore
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(store: MeetingStore) {
        self.store = store
        (statuses, publisher) = AsyncStream.makeStream(of: CallStatus.self)
    }

    var starts: [String] { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }

    func hold() { state.withLock { $0.isHeld = true } }
    func holdStop() { state.withLock { $0.stopIsHeld = true } }

    func release() {
        state.withLock {
            $0.isHeld = false
            $0.stopIsHeld = false
        }
    }

    func fail(with error: any Error) { state.withLock { $0.failure = error } }

    func start(title: String, id: UUID) async throws -> UUID {
        state.withLock {
            $0.starts.append(title)
            $0.meeting = id
            $0.isStarting = true
        }
        defer { state.withLock { $0.isStarting = false } }
        while state.withLock({ $0.isHeld }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        if let failure = state.withLock({ $0.failure }) { throw failure }
        let recording = Recording(startedAt: .now)
        try await store.create(Meeting.recorded(recording, title: title, id: id), recording: recording)
        for track in Recording.Track.allCases {
            let segment = try await store.updateRecording(id) { try $0.openSegment(track, at: 0) }
            try TestAudio.tonesWithSilence(at: store.url(of: segment, for: id), parts: [(1, true)], channels: 1)
        }
        return id
    }

    func stop(_ reason: Recording.StopReason) async throws {
        let id = state.withLock {
            $0.stops += 1
            return $0.meeting
        }
        while state.withLock({ $0.stopIsHeld || $0.isStarting }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if let id { try await store.updateRecording(id) { $0.stop(reason, at: 1) } }
        publisher.finish()
    }

    func publish(_ change: (inout CallStatus) -> Void = { _ in }) {
        var status = CallStatus(
            meeting: UUID(), phase: .recording, duration: 1, bytesWritten: 0, microphone: .recording, isMuted: false,
            microphoneName: "Micro", microphoneLevel: 0, isInCall: false, callLevel: 0, alerts: [])
        change(&status)
        publisher.yield(status)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct RecordingModelTests {
    nonisolated private static let answer = #"{"text":"Oui.","segments":[{"start":0,"end":1,"text":"Oui."}]}"#
    nonisolated private static let zoom = CallApp(name: "Zoom", bundleIdentifier: "us.zoom.xos")

    private let folder = Scratch.folder.appending(path: "recording")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let meetings: MeetingsModel
    private let access = FakeAccess(.granted)
    private let recorder: FakeRecorder
    private let made = OSAllocatedUnfairLock(initialState: 0)
    private let app = OSAllocatedUnfairLock(initialState: CallApp?.none)
    private let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    private let said = OSAllocatedUnfairLock(initialState: [String]())
    private let defaults: UserDefaults
    private let model: RecordingModel

    init() throws {
        let store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        let recorder = FakeRecorder(store: store)
        self.store = store
        self.recorder = recorder
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder), defaults: try Scratch.defaults())
        meetings = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(store: store, client: client, workFolder: folder.appending(path: "upload")),
            notices: try .fake(), defaults: try Scratch.defaults()
        ) { [said] text, _ in said.withLock { $0.append(text) } }
        defaults = try Scratch.defaults()
        defaults.set(true, forKey: RecordingPermissions.callAudioAskedKey)
        model = RecordingModel(
            meetings: meetings,
            permissions: RecordingPermissions(access: access.access, defaults: defaults),
            tools: RecordingTools(
                recorder: { [made] _ in
                    made.withLock { $0 += 1 }
                    return recorder
                },
                callApp: { [app] in app.withLock { $0 } }, now: { [clock] in clock.withLock { $0 } }))
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func load() async {
        await engines.load()
        await meetings.load()
        await model.permissions.refresh()
    }

    private func addEngine() -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        StubProtocol.register(host: host) { _ in (200, [:], Data(Self.answer.utf8)) }
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        return engines.add(
            Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k", testing: false)
    }

    private func pass(_ duration: Duration) { clock.withLock { $0 += duration } }

    private func startRecording() async throws -> OngoingRecording {
        model.record()
        let recording = try #require(model.current)
        recorder.publish()
        try await wait { recording.seconds == 1 }
        try await wait { try await !store.meetings().isEmpty }
        pass(.seconds(1))
        return recording
    }

    private func stopRecording() async throws {
        model.stop()
        try await wait { model.current == nil }
    }

    @Test func clickingRecordShowsTheRecordingBeforeAnythingIsOpened() async throws {
        await load()
        recorder.hold()

        model.record()

        let recording = try #require(model.current)
        #expect(model.isShown)
        #expect(recording.seconds == 0)
        #expect(recording.title == RecordingText.title(for: nil, at: recording.startedAt))
        #expect(meetings.recordingInProgress == recording.id)
        #expect(recorder.starts.isEmpty)
        recorder.release()
    }

    @Test func recordingBeforeThePermissionIsReadStillRecords() async throws {
        model.record()
        try await wait { model.current != nil }
        #expect(access.questions.isEmpty)
    }

    @Test func withoutTheMicrophoneRecordAsksForItFirst() async throws {
        access.set(.notAsked)
        await load()

        model.record()
        #expect(model.current == nil)
        #expect(meetings.showsRecording)
        #expect(made.withLock { $0 } == 0)
        #expect(access.questions.isEmpty)

        await model.permissions.askForTheMicrophone()
        model.record()
        #expect(model.current != nil)
    }

    @Test func aRefusedMicrophoneLeadsToTheSettings() async throws {
        await load()
        recorder.fail(with: CallRecorder.StartError.microphoneDenied)

        model.record()
        try await wait { model.current == nil }

        #expect(meetings.showsRecording)
        #expect(model.permissions.microphone == .denied)
        #expect(meetings.recordingInProgress == nil)
        #expect(meetings.failure == nil)
    }

    @Test func tooLittleSpaceLeavesNoMeetingBehind() async throws {
        await load()
        recorder.fail(with: CallRecorder.StartError.notEnoughSpace(available: 1_600_000_000))

        model.record()
        try await wait { model.current == nil }

        #expect(model.spaceLeft == 1_600_000_000)
        #expect(!meetings.showsRecording)
        #expect(meetings.recordingInProgress == nil)
        #expect(!meetings.isBusy)
        #expect(meetings.meetings.isEmpty)
        #expect(try await store.meetings().isEmpty)
    }

    @Test func aStartThatFailsSaysSo() async throws {
        await load()
        recorder.fail(with: CocoaError(.fileWriteNoPermission))

        model.record()
        try await wait { model.current == nil }

        #expect(meetings.failure != nil)
        #expect(meetings.meetings.isEmpty)
    }

    @Test func theTitleTakesTheNameOfTheCallApp() async throws {
        await load()
        app.withLock { $0 = Self.zoom }

        let recording = try await startRecording()
        let title = RecordingText.title(for: Self.zoom, at: recording.startedAt)
        try await wait { recording.title == title }
        try await wait { try await store.meeting(recording.id).title == title }

        recorder.publish { $0.callApp = CallApp(name: "Chrome", isBrowser: true) }
        try await wait { recording.call == .app("Chrome") }
        #expect(recording.title == title)
        try await stopRecording()
        #expect(meetings.meeting(recording.id)?.title == title)
    }

    @Test func recordingTwiceShowsTheSameRecording() async throws {
        await load()
        let recording = try await startRecording()
        meetings.open(nil)
        #expect(!model.isShown)

        model.record()

        #expect(model.isShown)
        #expect(model.current === recording)
        #expect(made.withLock { $0 } == 1)
    }

    @Test func stoppingHandsTheMeetingToTheTranscription() async throws {
        await load()
        let engine = addEngine()
        let recording = try await startRecording()

        try await stopRecording()

        #expect(meetings.recordingInProgress == nil)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
        #expect(meetings.shownMeeting?.id == recording.id)
        try await wait { meetings.jobs.isEmpty }
        #expect(meetings.meeting(recording.id)?.transcription.state == .done)
    }

    @Test func withoutAnEngineTheAudioIsKept() async throws {
        await load()
        let recording = try await startRecording()

        try await stopRecording()
        try await wait { meetings.jobs.isEmpty }

        let meeting = try #require(meetings.meeting(recording.id))
        #expect(meeting.transcription.state == .none)
        #expect(meeting.duration > 0)
        #expect(FileManager.default.fileExists(atPath: store.audioURL(for: recording.id).path))
    }

    @Test func aSecondPressRightAfterIsIgnored() async throws {
        await load()
        model.record()
        pass(.milliseconds(399))
        model.stop()
        #expect(model.current?.isStopping == false)

        pass(.milliseconds(1))
        model.stop()
        model.stop()
        #expect(model.current?.isStopping == true)
        try await wait { model.current == nil }
        #expect(recorder.stops == 1)
    }

    @Test func theMeetingIsOnlyHandedOverOnceTheFilesAreClosed() async throws {
        await load()
        let recording = try await startRecording()
        recorder.holdStop()

        model.stop()
        recorder.publish {
            $0.phase = .stopped(.user)
            $0.duration = 3
        }
        try await wait { recording.seconds == 3 }
        #expect(meetings.jobs.isEmpty)
        #expect(meetings.recordingInProgress == recording.id)

        recorder.release()
        try await wait { model.current == nil }
        #expect(meetings.countedDurations[recording.id] == 3)
    }

    @Test func aRecordingThatStopsByItselfIsFinishedToo() async throws {
        await load()
        let recording = try await startRecording()

        try await recorder.stop(.lowDisk)
        try await wait { model.current == nil }

        #expect(meetings.meeting(recording.id) != nil)
        try await wait { meetings.jobs.isEmpty }
    }

    @Test func aRecordingThatStopsByItselfShowsItAndSaysSo() async throws {
        await load()
        let recording = try await startRecording()
        recorder.holdStop()
        let stopping = Task { try await recorder.stop(.lowDisk) }

        recorder.publish {
            $0.phase = .stopped(.lowDisk)
            $0.duration = 61
        }
        try await wait { recording.isStopping }
        #expect(recording.levels == .stopped)
        #expect(said.withLock { $0.last } == localized("Recording stopped after \(Wording.spokenLength(61))"))

        let count = said.withLock { $0.count }
        recorder.release()
        try await stopping.value
        try await wait { model.current == nil }
        #expect(said.withLock { $0.count } == count)
    }

    @Test func theStartIsOnlySaidOnceItHappened() async throws {
        await load()
        recorder.hold()
        recorder.fail(with: CallRecorder.StartError.notEnoughSpace(available: 0))
        model.record()
        recorder.release()
        try await wait { model.current == nil }
        #expect(!said.withLock { $0.contains(localized("Recording started")) })
    }

    @Test func recordingBeforeTheListIsLoadedKeepsBoth() async throws {
        let older = Meeting(title: "Ancienne", createdAt: .now - 3_600, origin: .imported("a.m4a"), duration: 60)
        try await store.create(older)
        await model.permissions.refresh()
        model.record()
        let recording = try #require(model.current)
        try await wait { try await store.meetings().count == 2 }

        await load()
        #expect(meetings.meetings.map(\.id) == [older.id])
        #expect(meetings.jobs.isEmpty)
        #expect(model.isShown)

        pass(.seconds(1))
        try await stopRecording()
        #expect(meetings.meetings.map(\.id) == [recording.id, older.id])
        try await wait { meetings.jobs.isEmpty }
    }

    @Test func theCounterChangesOncePerSecond() async throws {
        let recording = OngoingRecording(startedAt: .now)
        let changes = OSAllocatedUnfairLock(initialState: 0)
        @Sendable func follow() {
            MainActor.assumeIsolated {
                withObservationTracking {
                    _ = recording.seconds
                    _ = recording.voice
                    _ = recording.call
                    _ = recording.disk
                } onChange: {
                    changes.withLock { $0 += 1 }
                }
            }
        }
        follow()
        for tick in 1...60 {
            let before = changes.withLock { $0 }
            recording.show(
                CallStatus(
                    meeting: recording.id, phase: .recording, duration: Double(tick) * 0.05, bytesWritten: 0,
                    microphone: .starting, isMuted: false, microphoneLevel: Float(tick) / 100, isInCall: false,
                    alerts: []))
            if changes.withLock({ $0 }) != before { follow() }
        }
        #expect(changes.withLock { $0 } == 3)
        #expect(recording.seconds == 3)
    }

    @Test func readingAnotherMeetingLeavesItOpenWhenTheRecordingEnds() async throws {
        let older = Meeting(title: "Ancienne", createdAt: .now - 3_600, origin: .imported("a.m4a"), duration: 60)
        try await store.create(older)
        await load()
        _ = try await startRecording()
        #expect(meetings.shownMeeting == nil)

        meetings.open(older.id)
        let focusRequests = meetings.listFocusRequests
        try await wait { recorder.starts.count == 1 }
        try await stopRecording()

        #expect(meetings.shownMeeting?.id == older.id)
        #expect(meetings.listFocusRequests == focusRequests)
    }

    @Test func bilbyStaysOpenWithoutAWindowWhileItRecords() async throws {
        await load()
        let delegate = BilbyAppDelegate(meetings: meetings, recording: model)
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))

        _ = try await startRecording()
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
    }

    @Test func finishingTheLastTranscriptionNeverQuitsDuringARecording() async throws {
        await load()
        let host = FakeDepartureHost()
        let departure = Departure(meetings: meetings, recording: model, host: host)
        let engine = addEngine()
        StubProtocol.hold(host: try #require(engines.account(for: engine)).host)
        let id = try #require(meetings.importFiles([try audio("a.wav")]).first)
        try await wait { meetings.jobs[id]?.isImporting == false }
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        host.reply(.quitWhenDone)
        let recording = try await startRecording()

        StubProtocol.release(host: try #require(engines.account(for: engine)).host)
        try await wait { meetings.jobs.isEmpty }
        #expect(host.terminations == 0)

        try await stopRecording()
        try await wait { host.terminations == 1 }
        #expect(meetings.meeting(recording.id)?.transcription.state == .done)
    }

    @Test func quittingWhenDoneNeverLeavesTheMicrophoneOpen() async throws {
        await load()
        let host = FakeDepartureHost()
        let departure = Departure(meetings: meetings, recording: model, host: host)
        let engine = addEngine()
        let server = try #require(engines.account(for: engine)).host
        StubProtocol.hold(host: server)
        let id = try #require(meetings.importFiles([try audio("a.wav")]).first)
        try await wait { meetings.jobs[id]?.isImporting == false }
        let recording = try await startRecording()

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        host.reply(.quitWhenDone)
        try await wait { model.current == nil }
        #expect(recorder.stops == 1)
        #expect(meetings.jobs[recording.id]?.engineID == nil)

        StubProtocol.release(host: server)
        try await wait { host.terminations == 1 }
        #expect(meetings.meeting(recording.id)?.transcription.state == TranscriptionStatus.State.none)
    }

    @Test func pressingStopAgainRightAfterTheEndKeepsTheTranscription() async throws {
        await load()
        let engine = addEngine()
        let recording = try await startRecording()
        var cancels = 0
        let press = {
            model.stop { cancels += 1 }
        }

        press()
        try await wait { model.current == nil }
        pass(.milliseconds(600))
        press()
        #expect(cancels == 0)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)

        pass(.milliseconds(400))
        press()
        #expect(cancels == 1)
    }

    @Test func aStopBeforeTheStartLeavesNothingBehind() async throws {
        await load()
        recorder.fail(with: CallRecorder.StartError.stopped)

        model.record()
        try await wait { model.current == nil }

        #expect(meetings.failure == nil)
        #expect(model.spaceLeft == nil)
        #expect(!meetings.showsRecording)
        #expect(meetings.meetings.isEmpty)
    }

    @Test func recordShowsTheSetupUntilTheCallAudioWasAskedOnce() async throws {
        defaults.removeObject(forKey: RecordingPermissions.callAudioAskedKey)
        let model = RecordingModel(
            meetings: meetings, permissions: RecordingPermissions(access: access.access, defaults: defaults),
            tools: RecordingTools(recorder: { [recorder] _ in recorder }, callApp: { nil }))
        await engines.load()
        await meetings.load()
        await model.permissions.refresh()

        model.record()
        #expect(model.current == nil)
        #expect(meetings.showsRecording)
        model.record()
        #expect(model.current == nil)

        model.startFromSetup()
        #expect(model.current != nil)
        try await wait { model.permissions.hasAskedForCallAudio }
    }

    @Test(arguments: [CallRecorder.StartError.notEnoughSpace(available: 0), .alreadyStarted])
    func aStartThatFailsLeavesTheOpenMeetingAlone(error: CallRecorder.StartError) async throws {
        let older = Meeting(title: "Ancienne", createdAt: .now - 3_600, origin: .imported("a.m4a"), duration: 60)
        try await store.create(older)
        await load()
        recorder.hold()
        recorder.fail(with: error)
        model.record()
        meetings.open(older.id)
        let focusRequests = meetings.listFocusRequests

        recorder.release()
        try await wait { model.current == nil }

        #expect(meetings.listFocusRequests == focusRequests)
        #expect(meetings.shownMeeting?.id == older.id)
    }

    @Test func theEarsFollowTheLevel() {
        let shown = { (decibels: Double) in
            OngoingRecording.Levels.shown(Float(pow(10, decibels / 20)))
        }
        #expect(OngoingRecording.Levels.shown(nil) == 0)
        #expect(OngoingRecording.Levels.shown(0) == 0)
        #expect(shown(-76) == 0)
        #expect(abs(shown(-41) - 0.38) < 0.001)
        #expect(abs(shown(-19) - 0.82) < 0.001)
        #expect(shown(0) == 1)
    }

    @Test func aLostMicrophoneFlattensTheEarAndSaysSince() throws {
        let start = try #require(
            Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 10, minute: 42)))
        let recording = OngoingRecording(startedAt: start)
        recording.show(
            CallStatus(
                meeting: recording.id, phase: .recording, duration: 600, bytesWritten: 0,
                microphone: .lost(since: 540), isMuted: false, isInCall: true, callLevel: 0.1, alerts: []))

        #expect(recording.voice == .lost(since: start.addingTimeInterval(540)))
        #expect(recording.levels.voice == nil)
        #expect(recording.levels.call != nil)
    }
}
