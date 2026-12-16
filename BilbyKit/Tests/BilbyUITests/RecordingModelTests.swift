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
    enum Command: CaseIterable {
        case start
        case pause
        case resume
        case stop
    }

    private struct State {
        var held: Set<Command> = []
        var waiting: Set<Command> = []
        var failures: [Command: any Error] = [:]
        var titles: [String] = []
        var commands: [Command] = []
        var meeting: UUID?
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

    var titles: [String] { state.withLock { $0.titles } }
    var commands: [Command] { state.withLock { $0.commands } }
    var stops: Int { commands.count { $0 == .stop } }

    func isWaiting(to command: Command) -> Bool { state.withLock { $0.waiting.contains(command) } }
    func hold(_ command: Command) { state.withLock { _ = $0.held.insert(command) } }
    func release() { state.withLock { $0.held = [] } }
    func fail(to command: Command, with error: any Error) { state.withLock { $0.failures[command] = error } }

    private func turn(of command: Command) async throws {
        state.withLock { _ = $0.waiting.insert(command) }
        while state.withLock({ $0.held.contains(command) }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try state.withLock {
            $0.waiting.remove(command)
            if let failure = $0.failures[command] { throw failure }
        }
    }

    func start(title: String, id: UUID) async throws -> UUID {
        state.withLock {
            $0.titles.append(title)
            $0.meeting = id
            $0.isStarting = true
        }
        defer { state.withLock { $0.isStarting = false } }
        try await turn(of: .start)
        let recording = Recording(startedAt: .now)
        try await store.create(Meeting.recorded(recording, title: title, id: id), recording: recording)
        for track in Recording.Track.allCases {
            let segment = try await store.updateRecording(id) { try $0.openSegment(track, at: 0) }
            try TestAudio.tonesWithSilence(at: store.url(of: segment, for: id), parts: [(1, true)], channels: 1)
        }
        return id
    }

    func pause() async {
        try? await turn(of: .pause)
        state.withLock { $0.commands.append(.pause) }
    }

    func resume() async throws {
        state.withLock { $0.commands.append(.resume) }
        try await turn(of: .resume)
    }

    func stop(_ reason: Recording.StopReason) async throws {
        let id = state.withLock {
            $0.commands.append(.stop)
            return $0.meeting
        }
        try await turn(of: .stop)
        while state.withLock({ $0.isStarting }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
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
    private let host = FakeDepartureHost()
    private let departure: Departure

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
        meetings = try Self.makeMeetings(engines: engines, store: store, folder: folder) { [said] text, _ in
            said.withLock { $0.append(text) }
        }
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
                callApp: { [app] in app.withLock { $0 } }, now: { [clock] in clock.withLock { $0 } },
                sleep: { [clock] duration in
                    let end = clock.withLock { $0 } + duration
                    while clock.withLock({ $0 }) < end { try await Task.sleep(for: .milliseconds(5)) }
                }))
        departure = Departure(meetings: meetings, recording: model, host: host) { [clock] in clock.withLock { $0 } }
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private static func makeMeetings(
        engines: EnginesModel, store: MeetingStore, folder: URL,
        announce: @escaping MeetingsModel.Announce = { _, _ in }
    ) throws -> MeetingsModel {
        MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: EngineClient(session: StubProtocol.session()),
                workFolder: folder.appending(path: "upload")),
            notices: try .fake(), defaults: try Scratch.defaults(), announce: announce)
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

    private func addHeldEngine() throws -> (engine: Engine, server: String) {
        let engine = addEngine()
        let server = try #require(engines.account(for: engine)).host
        StubProtocol.hold(host: server)
        return (engine, server)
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
        pass(.seconds(15))
        try await wait { model.current == nil }
    }

    private func startTranscribing() async throws -> (meeting: UUID, server: String) {
        let server = try addHeldEngine().server
        let id = try #require(meetings.importFiles([try audio("a.wav")]).first)
        try await wait { meetings.jobs[id]?.isImporting == false }
        return (id, server)
    }

    @Test func clickingRecordShowsTheRecordingBeforeAnythingIsOpened() async throws {
        await load()
        recorder.hold(.start)

        model.record()

        let recording = try #require(model.current)
        #expect(model.isShown)
        #expect(recording.seconds == 0)
        #expect(recording.title == RecordingText.title(for: nil, at: recording.startedAt))
        #expect(meetings.recordingInProgress == recording.id)
        #expect(recorder.titles.isEmpty)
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
        recorder.fail(to: .start, with: CallRecorder.StartError.microphoneDenied)

        model.record()
        try await wait { model.current == nil }

        #expect(meetings.showsRecording)
        #expect(model.permissions.microphone == .denied)
        #expect(meetings.recordingInProgress == nil)
        #expect(meetings.failure == nil)
    }

    @Test func tooLittleSpaceLeavesNoMeetingBehind() async throws {
        await load()
        recorder.fail(to: .start, with: CallRecorder.StartError.notEnoughSpace(available: 1_600_000_000))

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
        recorder.fail(to: .start, with: CocoaError(.fileWriteNoPermission))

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
        let (engine, server) = try addHeldEngine()
        let recording = try await startRecording()

        try await stopRecording()

        #expect(meetings.recordingInProgress == nil)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
        #expect(meetings.shownMeeting?.id == recording.id)
        StubProtocol.release(host: server)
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
        #expect(model.current?.state == .recording)

        pass(.milliseconds(1))
        model.stop()
        model.stop()
        #expect(model.current?.state == .closing)
        try await wait { model.current == nil }
        #expect(recorder.stops == 1)
    }

    @Test func theMeetingIsOnlyHandedOverOnceTheFilesAreClosed() async throws {
        await load()
        let recording = try await startRecording()
        recorder.hold(.stop)

        model.stop()
        pass(.seconds(15))
        try await wait { recorder.stops == 1 }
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
        recorder.hold(.stop)
        let stopping = Task { try await recorder.stop(.lowDisk) }

        recorder.publish {
            $0.phase = .stopped(.lowDisk)
            $0.duration = 61
        }
        try await wait { recording.state == .closing }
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
        recorder.hold(.start)
        recorder.fail(to: .start, with: CallRecorder.StartError.notEnoughSpace(available: 0))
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
        try await wait { recorder.titles.count == 1 }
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
        let server = try await startTranscribing().server
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        host.reply(.quitWhenDone)
        let recording = try await startRecording()

        StubProtocol.release(host: server)
        try await wait { meetings.jobs.isEmpty }
        #expect(host.terminations == 0)

        try await stopRecording()
        try await wait { host.terminations == 1 }
        #expect(meetings.meeting(recording.id)?.transcription.state == .done)
    }

    @Test func quittingWhenDoneNeverLeavesTheMicrophoneOpen() async throws {
        await load()
        let server = try await startTranscribing().server
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        let recording = try await startRecording()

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
        let engine = try addHeldEngine().engine
        let recording = try await startRecording()
        var cancels = 0
        let press = {
            model.stop { cancels += 1 }
        }

        press()
        pass(.seconds(1))
        press()
        #expect(model.current?.state == .stopped)
        #expect(cancels == 0)
        pass(.seconds(14))
        try await wait { model.current == nil }
        pass(.milliseconds(600))
        press()
        #expect(cancels == 0)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)

        pass(.milliseconds(400))
        press()
        #expect(cancels == 1)
    }

    @Test func stoppingCanBeTakenBackForFifteenSeconds() async throws {
        await load()
        let recording = try await startRecording()

        model.stop()
        #expect(recording.state == .stopped)
        #expect(recording.levels == .stopped)
        try await wait { recording.secondsToResume == 15 }
        pass(.milliseconds(14_500))
        try await wait { recording.secondsToResume == 1 }

        model.resume()
        #expect(recording.state == .recording)
        #expect(recording.isOpening)
        pass(.seconds(60))
        recorder.publish { $0.duration = 76 }
        try await wait { recording.seconds == 76 }
        #expect(recording.state == .recording)
        try await wait { said.withLock { $0.last } == localized("Recording resumed") }
        #expect(recorder.commands == [.pause, .resume])

        model.stop()
        try await wait { recording.secondsToResume == 15 }
        pass(.seconds(15))
        try await wait { model.current == nil }
        #expect(recorder.commands == [.pause, .resume, .pause, .stop])
        #expect(meetings.meetings.map(\.id) == [recording.id])
    }

    @Test func aSecondPressNeverResumesRightAfterAStop() async throws {
        await load()
        let recording = try await startRecording()

        model.stop()
        pass(.milliseconds(399))
        model.resume()
        #expect(recording.state == .stopped)

        pass(.milliseconds(1))
        model.resume()
        model.stop()
        #expect(recording.state == .recording)
    }

    @Test func theCountdownWaitsUnderThePointer() async throws {
        await load()
        let recording = try await startRecording()
        model.stop()
        pass(.seconds(5))
        try await wait { recording.secondsToResume == 10 }

        model.pointer(isOver: true, .view)
        pass(.seconds(60))
        model.pointer(isOver: true, .band)
        model.pointer(isOver: false, .view)
        pass(.seconds(60))
        #expect(recording.state == .stopped)

        model.pointer(isOver: false, .band)
        pass(.seconds(9))
        try await wait { recording.secondsToResume == 1 }
        #expect(recording.state == .stopped)
        pass(.seconds(1))
        try await wait { model.current == nil }
    }

    @Test func aPointerThatLeftDuringTheRecordingNeverHoldsTheNextCountdown() async throws {
        await load()
        _ = try await startRecording()
        model.stop()
        model.pointer(isOver: true, .view)
        pass(.seconds(1))
        model.resume()
        pass(.seconds(1))

        model.stop()
        model.pointer(isOver: true, .band)
        model.pointer(isOver: false, .band)
        pass(.seconds(15))
        try await wait { model.current == nil }
    }

    @Test func keepingWithoutTranscribingSendsNothing() async throws {
        await load()
        let server = try #require(engines.account(for: addEngine())).host
        let recording = try await startRecording()
        model.stop()

        #expect(RecordingText.next(engines, for: recording) != localized("The audio stays in Bilby."))
        model.keepWithoutTranscribing()
        #expect(recording.state == .closing)
        #expect(RecordingText.next(engines, for: recording) == localized("The audio stays in Bilby."))
        try await wait { model.current == nil }
        #expect(meetings.jobs[recording.id]?.engineID == nil)
        try await wait { meetings.jobs.isEmpty }

        let meeting = try #require(meetings.meeting(recording.id))
        #expect(meeting.transcription.state == .none)
        #expect(meeting.duration > 0)
        #expect(meetings.shownMeeting?.id == recording.id)
        #expect(recorder.stops == 1)
        #expect(StubProtocol.requests(for: server).isEmpty)
    }

    @Test func keepingRightAfterTheCountdownStillSendsNothing() async throws {
        await load()
        let server = try addHeldEngine().server
        let recording = try await startRecording()
        recorder.hold(.stop)
        model.stop()
        pass(.seconds(15))
        try await wait { recording.state == .closing }

        model.keepWithoutTranscribing()
        recorder.release()
        try await wait { model.current == nil }
        try await wait { meetings.jobs.isEmpty }

        #expect(StubProtocol.requests(for: server).isEmpty)
        #expect(meetings.meeting(recording.id)?.transcription.state == TranscriptionStatus.State.none)
    }

    @Test func theEngineIsTheDefaultOneWhenTheCountdownEnds() async throws {
        await load()
        let first = addEngine()
        let recording = try await startRecording()
        model.stop()

        let second = try addHeldEngine().engine
        engines.makeDefault(second)
        #expect(first.id != second.id)
        pass(.seconds(15))
        try await wait { model.current == nil }

        #expect(meetings.jobs[recording.id]?.engineID == second.id)
    }

    @Test func recordingDuringTheCountdownShowsTheStoppedRecording() async throws {
        await load()
        let recording = try await startRecording()
        model.stop()
        meetings.open(nil)

        model.record()

        #expect(model.isShown)
        #expect(model.current === recording)
        #expect(recording.state == .stopped)
        #expect(made.withLock { $0 } == 1)
    }

    @Test func aResumeThatFailsStillKeepsTheMeeting() async throws {
        await load()
        let (engine, server) = try addHeldEngine()
        let recording = try await startRecording()
        recorder.fail(to: .resume, with: CocoaError(.fileWriteOutOfSpace))
        model.stop()
        pass(.seconds(1))

        model.resume()
        try await wait { model.current == nil }

        #expect(meetings.failure != nil)
        #expect(!said.withLock { $0.contains(localized("Recording resumed")) })
        #expect(recorder.commands == [.pause, .resume, .stop])
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
        StubProtocol.release(host: server)
        try await wait { meetings.jobs.isEmpty }
        #expect(meetings.meeting(recording.id)?.transcription.state == .done)
    }

    @Test func resumingWaitsForThePauseToEnd() async throws {
        await load()
        _ = try await startRecording()
        recorder.hold(.pause)
        model.stop()
        pass(.seconds(1))
        model.resume()
        pass(.seconds(1))
        model.stop()
        try await wait { recorder.isWaiting(to: .pause) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.commands.isEmpty)

        recorder.release()
        try await wait { recorder.commands.count == 3 }
        #expect(recorder.commands == [.pause, .resume, .pause])
    }

    @Test func aLackOfSpaceCannotBeTakenBack() async throws {
        await load()
        let recording = try await startRecording()
        recorder.hold(.stop)
        let stopping = Task { try await recorder.stop(.lowDisk) }
        recorder.publish { $0.phase = .stopped(.lowDisk) }
        try await wait { recording.state == .closing }

        pass(.seconds(1))
        model.resume()
        #expect(recording.state == .closing)
        #expect(!recorder.commands.contains(.resume))

        recorder.release()
        try await stopping.value
        try await wait { model.current == nil }
        #expect(recorder.stops == 1)
    }

    @Test func anOldCountdownNeverEndsTheNextRecording() async throws {
        await load()
        let recording = try await startRecording()
        model.stop()
        try await recorder.stop(.lowDisk)
        try await wait { model.current == nil }

        recorder.hold(.start)
        model.record()
        let next = try #require(model.current)
        pass(.seconds(20))
        try await Task.sleep(for: .milliseconds(50))

        #expect(next.id != recording.id)
        #expect(next.state == .recording)
        recorder.release()
    }

    @Test func theArrowsReachTheRecordingAndKeepTheFocus() async throws {
        let older = Meeting(title: "Ancienne", createdAt: .now - 3_600, origin: .imported("a.m4a"), duration: 60)
        try await store.create(older)
        await load()
        let recording = try await startRecording()
        #expect(meetings.openID == recording.id)
        #expect(model.awaitsFocus)
        model.awaitsFocus = false

        meetings.open(older.id)
        #expect(!model.isShown)
        #expect(meetings.openID == older.id)

        meetings.open(recording.id)
        #expect(model.isShown)
        #expect(meetings.openID == recording.id)
        #expect(!model.awaitsFocus)

        model.record()
        #expect(model.awaitsFocus)
    }

    @Test func withoutAnEngineThereIsNothingToKeepFromTranscribing() async throws {
        await load()
        _ = try await startRecording()
        model.stop()
        #expect(model.canResume)
        #expect(!model.canKeepWithoutTranscribing)

        _ = addEngine()
        #expect(model.canKeepWithoutTranscribing)
    }

    @Test func theLevelsNeverRedrawTheWindow() async throws {
        await load()
        let recording = try await startRecording()
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = model.current?.state
            _ = model.current?.title
            _ = model.isShown
            _ = model.isSettingUp
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        for tick in 1...40 {
            recorder.publish {
                $0.duration = 1 + Double(tick) / 20
                $0.microphoneLevel = Float(tick) / 100
            }
        }
        try await wait { recording.seconds == 3 }

        #expect(changes.withLock { $0 } == 0)
    }

    @Test func quittingWhileRecordingAsksFirst() async throws {
        await load()
        let recording = try await startRecording()
        recorder.publish {
            $0.duration = 720
            $0.isInCall = true
        }
        try await wait { recording.seconds == 720 }

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        #expect(host.questions == [QuitQuestion(recordedFor: 720, isInCall: true)])
        #expect(host.questions.first?.choices.map(\.answer) == [.stay, .stopAndQuit])

        host.reply(.stay)
        #expect(departure.state == .idle)
        #expect(recording.state == .recording)
        #expect(recorder.commands.isEmpty)
    }

    @Test func stopAndQuitKeepsTheAudioAndSendsNothing() async throws {
        await load()
        let server = try #require(engines.account(for: addEngine())).host
        let recording = try await startRecording()
        recorder.hold(.stop)
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.stopAndQuit)
        #expect(recording.state == .closing)
        #expect(host.terminations == 0)
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        recorder.release()
        try await wait { host.terminations == 1 }

        #expect(host.questions.count == 1)
        #expect(meetings.jobs.isEmpty)
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateNow)
        #expect(try await store.recording(for: recording.id).stopReason == .user)

        let next = try Self.makeMeetings(engines: engines, store: store, folder: folder)
        await next.load()
        #expect(next.selected?.id == recording.id)
        try await wait { next.jobs.isEmpty }
        let meeting = try #require(next.meeting(recording.id))
        #expect(meeting.duration > 0)
        #expect(next.card(for: meeting, now: .now)?.actions.contains(.transcribe) == true)
        #expect(StubProtocol.requests(for: server).isEmpty)
    }

    @Test func stopAndQuitAsksAboutTheTranscriptionsNext() async throws {
        await load()
        let (transcribed, server) = try await startTranscribing()
        let recording = try await startRecording()
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.stopAndQuit)
        try await wait { host.questions.count == 2 }
        #expect(host.questions.last == QuitQuestion(jobs: 1, importing: 0))
        #expect(host.terminations == 0)

        host.reply(.quitWhenDone)
        StubProtocol.release(host: server)
        try await wait { host.terminations == 1 }
        #expect(meetings.meeting(transcribed)?.transcription.state == .done)
        #expect(meetings.meeting(recording.id)?.transcription.state == TranscriptionStatus.State.none)
    }

    @Test func quittingDuringTheCountdownStartsTheTranscriptionThenAsks() async throws {
        await load()
        let engine = try addHeldEngine().engine
        let recording = try await startRecording()
        model.stop()
        model.pointer(isOver: true, .view)

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        #expect(recording.state == .closing)
        try await wait { !host.questions.isEmpty }

        #expect(host.questions == [QuitQuestion(jobs: 1, importing: 0)])
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
        #expect(recorder.commands == [.pause, .stop])
        host.reply(.stay)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
    }

    @Test func aRecordingThatEndsDuringTheQuestionReplacesIt() async throws {
        await load()
        let engine = try addHeldEngine().engine
        _ = try await startRecording()
        _ = departure.shouldTerminate(isSystemQuit: false)

        try await recorder.stop(.lowDisk)
        try await wait { host.questions.count == 2 }

        #expect(host.dismissals == 1)
        #expect(host.questions.last == QuitQuestion(jobs: 1, importing: 0))
    }

    @Test func aRecordingThatFailsToStartDuringTheQuestionKeepsBilbyOpen() async throws {
        await load()
        recorder.hold(.start)
        recorder.fail(to: .start, with: CallRecorder.StartError.notEnoughSpace(available: 0))
        model.record()
        _ = departure.shouldTerminate(isSystemQuit: false)

        recorder.release()
        try await wait { model.spaceLeft != nil }
        await meetings.notices.waitForPosts()
        try await Task.sleep(for: .milliseconds(50))

        #expect(host.dismissals == 1)
        #expect(host.terminations == 0)
        #expect(departure.state == .idle)
    }

    @Test(arguments: [false, true])
    func filesThatNeverCloseDoNotHoldBilbyOpen(isStopped: Bool) async throws {
        await load()
        _ = try await startRecording()
        recorder.hold(.stop)
        if isStopped { model.stop() }
        _ = departure.shouldTerminate(isSystemQuit: false)
        if !isStopped { host.reply(.stopAndQuit) }

        pass(.seconds(1))
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        pass(.seconds(1))
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateNow)
        recorder.release()
    }

    @Test func aRecordingThatNeverStartsLetsBilbyQuit() async throws {
        await load()
        recorder.hold(.start)
        recorder.fail(to: .start, with: CallRecorder.StartError.stopped)
        model.record()
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.stopAndQuit)
        recorder.release()

        try await wait { host.terminations == 1 }
        #expect(meetings.meetings.isEmpty)
    }

    @Test(arguments: [false, true])
    func shuttingDownTheMacIsNeverHeldUp(isStopped: Bool) async throws {
        await load()
        _ = try await startRecording()
        if isStopped { model.stop() } else { _ = departure.shouldTerminate(isSystemQuit: false) }

        #expect(departure.shouldTerminate(isSystemQuit: true) == .terminateNow)

        #expect(host.dismissals == (isStopped ? 0 : 1))
        #expect(host.questions.count == (isStopped ? 0 : 1))
        #expect(host.terminations == 0)
        #expect(recorder.stops == 0)
    }

    @Test func aStopBeforeTheStartLeavesNothingBehind() async throws {
        await load()
        recorder.fail(to: .start, with: CallRecorder.StartError.stopped)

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
        recorder.hold(.start)
        recorder.fail(to: .start, with: error)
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
