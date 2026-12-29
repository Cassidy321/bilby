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
        var mutes: [Bool] = []
        var muteIsHeld = false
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
    var mutes: [Bool] { state.withLock { $0.mutes } }

    func hold() { state.withLock { $0.isHeld = true } }
    func holdStop() { state.withLock { $0.stopIsHeld = true } }
    func holdMute() { state.withLock { $0.muteIsHeld = true } }

    func release() {
        state.withLock {
            $0.isHeld = false
            $0.stopIsHeld = false
            $0.muteIsHeld = false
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

    func mute() async { await changeMute(to: true) }
    func unmute() async { await changeMute(to: false) }

    private func changeMute(to isMuted: Bool) async {
        while isMuted, state.withLock({ $0.muteIsHeld }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        state.withLock { $0.mutes.append(isMuted) }
    }

    func publish(_ change: (inout CallStatus) -> Void = { _ in }) {
        publisher.yield(.recording(change))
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
    private let center = FakeNoticeCenter()
    private let frontmost = Frontmost()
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
        meetings = try Self.makeMeetings(
            engines: engines, store: store, folder: folder, notices: try .fake(center, frontmost: frontmost)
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
        departure = Departure(meetings: meetings, recording: model, host: host) { [clock] in clock.withLock { $0 } }
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private static func makeMeetings(
        engines: EnginesModel, store: MeetingStore, folder: URL, notices: Notices? = nil,
        announce: @escaping MeetingsModel.Announce = { _, _ in }
    ) throws -> MeetingsModel {
        MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: EngineClient(session: StubProtocol.session()),
                workFolder: folder.appending(path: "upload")),
            notices: try notices ?? .fake(), defaults: try Scratch.defaults(), announce: announce)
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
        #expect(recording.wave.isStopped)
        #expect(said.withLock { $0.last } == RecordingText.stoppedForSpace)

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
        try await wait { model.current == nil }
        pass(.milliseconds(600))
        press()
        #expect(cancels == 0)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)

        pass(.milliseconds(400))
        press()
        #expect(cancels == 1)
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

    @Test func theDiskKeepsOnlyWhatItShows() {
        let sizes: [Int64] = [
            0, 499_999, 500_000, 1_500_000, 141_499_999, 141_500_000, 141_500_001, 999_499_999, 999_500_000,
            999_999_999, 1_000_000_000, 1_049_999_999, 1_050_000_000, 9_999_999_999, 10_000_000_000,
            212_400_000_000, 212_999_999_999,
        ]
        for size in sizes {
            for available in [size, nil] {
                let raw = OngoingRecording.Disk(written: size, available: available)
                let kept = OngoingRecording.Disk.shown(written: size, available: available)
                #expect(RecordingText.disk(kept) == RecordingText.disk(raw), "\(size)")
            }
        }
    }

    @Test func writingOnlyRedrawsTheFactsWhenTheirTextChanges() {
        let recording = OngoingRecording(startedAt: .now)
        let changes = OSAllocatedUnfairLock(initialState: 0)
        @Sendable func follow() {
            MainActor.assumeIsolated {
                withObservationTracking {
                    _ = recording.disk
                } onChange: {
                    changes.withLock { $0 += 1 }
                }
            }
        }
        for tick in 0..<200 {
            let before = changes.withLock { $0 }
            recording.show(
                .recording {
                    $0.duration = 600 + Double(tick) / 20
                    $0.bytesWritten = 141_100_000 + Int64(tick) * 1_600
                    $0.availableCapacity = 212_450_000_000 - Int64(tick) * 1_600
                })
            if tick == 0 || changes.withLock({ $0 }) != before { follow() }
        }
        #expect(
            RecordingText.disk(recording.disk)
                == RecordingText.disk(.init(written: 141_000_000, available: 212_400_000_000)))
        #expect(changes.withLock { $0 } <= 1)
    }

    @Test func lowSpaceOnlyRedrawsWhenItsTextChanges() async throws {
        let recording = OngoingRecording(startedAt: .now)
        let changes = OSAllocatedUnfairLock(initialState: 0)
        @Sendable func follow() {
            MainActor.assumeIsolated {
                withObservationTracking {
                    _ = recording.alert
                } onChange: {
                    changes.withLock { $0 += 1 }
                }
            }
        }
        let available: Int64 = 900_000_000
        for tick in 0..<200 {
            let before = changes.withLock { $0 }
            recording.show(
                .recording {
                    $0.duration = 600 + Double(tick) / 20
                    let left = RecordingSpace.recordingLeft(available: available, afterRecording: $0.duration)
                    $0.alerts = [.lowDisk(available: available, recordingLeft: left)]
                })
            if tick == 0 || changes.withLock({ $0 }) != before { follow() }
        }
        #expect(recording.alert?.kind == .lowDisk)
        #expect(changes.withLock { $0 } <= 1)
    }

    @Test func theLevelsNeverRedrawTheWindow() async throws {
        await load()
        let recording = try await startRecording()
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = model.current?.isStopping
            _ = model.current?.title
            _ = model.isShown
            _ = model.isSettingUp
            _ = model.canMute
            _ = recording.voice
            _ = recording.isOpening
            _ = recording.isCallRecorded
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        for tick in 1...40 {
            recorder.publish {
                $0.duration = 1 + Double(tick) / 20
                $0.microphoneLevel = Float(tick) / 100
                $0.alerts = [.lowDisk(available: 900_000_000 - Int64(tick), recordingLeft: 600)]
            }
        }
        try await wait { recording.seconds == 3 }

        #expect(changes.withLock { $0 } == 0)
    }

    private var isSaidToBeBack: Bool {
        said.withLock { $0.contains(localized("Your voice is being recorded again")) }
    }

    @Test func mutingFlattensTheVoiceAndKeepsTheCallRecording() async throws {
        await load()
        let recording = try await startRecording()
        recorder.publish {
            $0.duration = 60
            $0.isInCall = true
            $0.microphoneLevel = 0.1
            $0.callLevel = 0.1
        }
        try await wait { recording.seconds == 60 }
        recorder.holdMute()

        model.toggleMute()

        let since = BilbyJSON.wholeSeconds(recording.startedAt).addingTimeInterval(60)
        #expect(recording.voice == .muted(since: since))
        #expect(recording.levels.voice == nil)
        #expect(recording.levels.call != nil)
        #expect(recording.wave.latest == WaveHistory.Bar(voice: nil, call: recording.levels.call))
        #expect(recorder.mutes.isEmpty)
        #expect(said.withLock { $0.last } == localized("Your voice is muted. The call is still being recorded."))

        recorder.publish {
            $0.duration = 61
            $0.isInCall = true
            $0.microphoneLevel = 0.1
            $0.callLevel = 0.2
        }
        try await wait { recording.seconds == 61 }
        #expect(recording.levels.voice == nil)
        #expect(recording.levels.call == OngoingRecording.Levels.shown(0.2))
        #expect(recording.wave.latest == WaveHistory.Bar(voice: nil, call: OngoingRecording.Levels.shown(0.2)))
        #expect(!recording.isStopping)
        #expect(recorder.stops == 0)

        recorder.release()
        try await wait { recorder.mutes == [true] }
        model.toggleMute()
        #expect(recording.voice == .heard(microphone: "Micro", since: nil))
        #expect(recording.levels.voice == 0)
        #expect(recording.wave.latest.voice == 0)
        #expect(!isSaidToBeBack)
        try await wait { recorder.mutes == [true, false] }
        recorder.publish { $0.duration = 62 }
        try await wait { isSaidToBeBack }
        recorder.publish { $0.duration = 63 }
        try await wait { recording.seconds == 63 }
        #expect(said.withLock { $0.filter { $0 == localized("Your voice is being recorded again") }.count } == 1)
    }

    @Test func quickMutesReachTheRecorderInOrder() async throws {
        await load()
        _ = try await startRecording()
        recorder.holdMute()
        for _ in 0..<7 { model.toggleMute() }
        #expect(model.current?.isMuted == true)

        recorder.release()
        try await wait { recorder.mutes.count == 7 }
        #expect(recorder.mutes == [true, false, true, false, true, false, true])
    }

    @Test func theVoiceIsOnlyMutedWhileItIsRecorded() async throws {
        await load()
        #expect(!model.canMute)
        model.toggleMute()
        #expect(recorder.mutes.isEmpty)

        let recording = try await startRecording()
        #expect(model.canMute)
        recorder.publish {
            $0.duration = 60
            $0.microphone = .lost(since: 50)
        }
        try await wait { recording.seconds == 60 }
        #expect(!model.canMute)
        model.toggleMute()
        #expect(!recording.isMuted)

        recorder.publish { $0.duration = 61 }
        try await wait { recording.seconds == 61 }
        model.toggleMute()
        #expect(recording.isMuted)
        #expect(model.canMute)
        recorder.holdStop()
        model.stop()
        #expect(!model.canMute)
        recorder.release()
        try await wait { model.current == nil }
        #expect(!model.canMute)
    }

    @Test func theVoiceIsOnlySaidToBeBackOnceAMicrophoneRecordsIt() async throws {
        await load()
        let recording = try await startRecording()
        model.toggleMute()
        model.toggleMute()

        recorder.publish {
            $0.duration = 10
            $0.microphone = .interrupted(since: 9)
        }
        recorder.publish {
            $0.duration = 20
            $0.microphone = .lost(since: 9)
        }
        try await wait { recording.seconds == 20 }
        #expect(recording.isVoiceLost)
        #expect(!isSaidToBeBack)

        recorder.publish { $0.duration = 30 }
        try await wait { isSaidToBeBack }
    }

    @Test func aVoiceMutedBeforeTheMicrophoneOpensIsNotCalledRecordedAfterwards() async throws {
        await load()
        model.record()
        let recording = try #require(model.current)
        model.toggleMute()
        #expect(recording.isOpening)

        recorder.publish {
            $0.duration = 2
            $0.microphone = .muted(since: 0)
            $0.microphoneName = nil
            $0.microphoneLevel = nil
        }
        try await wait { recording.seconds == 2 }
        #expect(!recording.isOpening)
        #expect(recording.isMuted)

        model.toggleMute()
        recorder.publish {
            $0.duration = 3
            $0.microphone = .interrupted(since: 2)
            $0.microphoneName = nil
        }
        try await wait { recording.seconds == 3 }
        #expect(recording.voice == .opening)
        #expect(!isSaidToBeBack)

        recorder.publish { $0.duration = 4 }
        try await wait { isSaidToBeBack }
        #expect(recording.voice == .heard(microphone: "Micro", since: nil))
    }

    @Test func anAlertNeverStopsTheRecording() async throws {
        await load()
        let recording = try await startRecording()

        recorder.publish {
            $0.duration = 60
            $0.isInCall = true
            $0.microphone = .lost(since: 3)
            $0.alerts = [
                .heardNothingFromTheCall, .microphoneLost(since: 3),
                .lowDisk(available: 900_000_000, recordingLeft: 600),
            ]
        }
        try await wait { recording.alert?.kind == .voiceLost }

        #expect(!recording.isStopping)
        #expect(model.canStop)
        #expect(recorder.stops == 0)
    }

    @Test func onlyWhatLosesTheCallSendsANotice() async throws {
        await load()
        center.set(.allowed)
        meetings.notices.tellsTranscriptions = false
        let recording = try await startRecording()
        let alerts: [CallAlert] = [
            .microphoneChanged(at: 59, interruption: 1, from: "A", to: "Micro"),
            .heardNothingFromTheCall, .lowDisk(available: 900_000_000, recordingLeft: 600), .microphoneLost(since: 59),
        ]

        for count in 1...alerts.count {
            for tick in 0..<3 {
                recorder.publish {
                    $0.duration = 60 + Double(count) + Double(tick) / 20
                    $0.isInCall = true
                    $0.alerts = Array(alerts.prefix(count))
                }
            }
            try await wait { recording.seconds == 60 + count }
        }
        try await wait { recording.alerts.count == alerts.count }
        await meetings.notices.waitForPosts()

        let posted = center.posted
        #expect(posted.map(\.subject) == [.alert(.nothingHeard), .alert(.lowDisk), .alert(.voiceLost)])
        #expect(posted.allSatisfy { $0.isSilent && !$0.showsInFront && $0.meetingID == recording.id })
        #expect(Set(posted.map(\.identifier)).count == 3)
        #expect(center.requests == 0)
    }

    @Test func anAlertSeenInBilbySendsNoNotice() async throws {
        await load()
        frontmost.isFrontmost = true
        let recording = try await startRecording()

        recorder.publish {
            $0.duration = 60
            $0.alerts = [.microphoneLost(since: 3)]
        }
        try await wait { recording.alert?.kind == .voiceLost }
        frontmost.isFrontmost = false
        recorder.publish {
            $0.duration = 200
            $0.alerts = [.microphoneLost(since: 3)]
        }
        try await wait { recording.seconds == 200 }
        await meetings.notices.waitForPosts()

        #expect(center.posted.isEmpty)
        let lost = RecordingText.title(of: try #require(recording.alert))
        #expect(said.withLock { $0.filter { $0 == lost }.count } == 1)
    }

    @Test func aNoticeLeadsBackToTheRecording() async throws {
        let older = Meeting(title: "Ancienne", createdAt: .now - 3_600, origin: .imported("a.m4a"), duration: 60)
        try await store.create(older)
        await load()
        let recording = try await startRecording()
        meetings.open(older.id)
        #expect(!model.isShown)

        meetings.reveal(recording.id)
        #expect(model.isShown)

        try await stopRecording()
        meetings.open(older.id)
        meetings.reveal(recording.id)
        #expect(meetings.shownMeeting?.id == recording.id)
    }

    @Test(arguments: [true, false])
    func runningOutOfSpaceKeepsTheRecordingAndTranscribesIt(isShown: Bool) async throws {
        await load()
        frontmost.isFrontmost = true
        let engine = addEngine()
        let recording = try await startRecording()
        if !isShown { meetings.open(nil) }

        recorder.publish {
            $0.phase = .stopped(.lowDisk)
            $0.duration = 61
        }
        try await wait { recording.isStopping }
        try await recorder.stop(.lowDisk)
        try await wait { model.current == nil }
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
        try await wait { meetings.jobs.isEmpty }
        await meetings.notices.waitForPosts()

        let meeting = try #require(meetings.meeting(recording.id))
        #expect(meeting.transcription.state == .done)
        let notice = Notice(
            subject: .stoppedForSpace, meetingID: recording.id, title: recording.title,
            body: RecordingText.stoppedForSpace, showsInFront: true, isSilent: true)
        #expect(center.posted == (isShown ? [] : [notice]))
        await meetings.read(meeting)
        #expect(
            meetings.notes(of: recording.id) == [
                .outOfSpace(at: BilbyJSON.wholeSeconds(recording.startedAt).addingTimeInterval(meeting.duration))
            ])
    }

    @Test func turningTheSettingOnDuringACallAsksOnceItIsOver() async throws {
        await load()
        meetings.notices.tellsTranscriptions = false
        _ = try await startRecording()

        meetings.notices.tellsTranscriptions = true
        await meetings.notices.waitForPermission()
        #expect(center.requests == 0)

        try await stopRecording()
        await meetings.notices.waitForPermission()
        #expect(center.requests == 1)
    }

    @Test func quittingNeverAsksForThePermission() async throws {
        await load()
        _ = try await startRecording()
        _ = departure.shouldTerminate(isSystemQuit: false)
        host.reply(.stopAndQuit)
        try await wait { host.terminations == 1 }
        await meetings.notices.waitForPermission()
        #expect(center.requests == 0)
    }

    @Test func alertsAreAllowedEvenWhenTranscriptionsAreNotTold() async throws {
        await load()
        meetings.notices.tellsTranscriptions = false
        _ = try await startRecording()
        #expect(center.requests == 0)

        try await stopRecording()
        await meetings.notices.waitForPermission()
        #expect(center.requests == 1)
    }

    @Test func theNoticePermissionIsNeverAskedForDuringACall() async throws {
        await load()
        let (transcribed, server) = try await startTranscribingDuringARecording()

        try await wait { meetings.jobs[transcribed]?.task != nil }
        await meetings.notices.waitForPermission()
        #expect(center.requests == 0)

        try await stopRecording()
        await meetings.notices.waitForPermission()
        #expect(center.requests == 1)
        StubProtocol.release(host: server)
        try await wait { meetings.jobs.isEmpty }
    }

    @Test func aTranscriptionThatEndsDuringACallMakesNoSound() async throws {
        await load()
        let (transcribed, server) = try await startTranscribingDuringARecording()

        StubProtocol.release(host: server)
        try await wait { meetings.jobs.isEmpty }
        await meetings.notices.waitForPosts()

        #expect(center.posted.map(\.meetingID) == [transcribed])
        #expect(center.posted.first?.isSilent == true)
    }

    private func startTranscribingDuringARecording() async throws -> (meeting: UUID, server: String) {
        _ = try await startRecording()
        return try await startTranscribing()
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
        #expect(!recording.isStopping)
        #expect(recorder.stops == 0)
    }

    @Test func stopAndQuitKeepsTheAudioAndSendsNothing() async throws {
        await load()
        let server = try #require(engines.account(for: addEngine())).host
        let recording = try await startRecording()
        recorder.holdStop()
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.stopAndQuit)
        #expect(recording.isStopping)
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
        #expect(next.selected == nil)
        #expect(next.meetings.map(\.id) == [recording.id])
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

    @Test func quittingRightAfterAStopKeepsTheTranscriptionAndAsks() async throws {
        await load()
        let engine = try addHeldEngine().engine
        let recording = try await startRecording()
        recorder.holdStop()
        model.stop()

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        #expect(host.questions.isEmpty)
        recorder.release()
        try await wait { !host.questions.isEmpty }

        #expect(host.questions == [QuitQuestion(jobs: 1, importing: 0)])
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
        #expect(recorder.stops == 1)
        host.reply(.stay)
        #expect(meetings.jobs[recording.id]?.engineID == engine.id)
    }

    @Test func quittingWhenDoneKeepsTheTranscriptionOfARecordingJustStopped() async throws {
        await load()
        let (_, server) = try await startTranscribing()
        _ = departure.shouldTerminate(isSystemQuit: false)
        let recording = try await startRecording()
        recorder.holdStop()
        model.stop()

        host.reply(.quitWhenDone)
        recorder.release()
        StubProtocol.release(host: server)
        try await wait { host.terminations == 1 }

        #expect(meetings.meeting(recording.id)?.transcription.state == .done)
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
        recorder.hold()
        recorder.fail(with: CallRecorder.StartError.notEnoughSpace(available: 0))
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
        recorder.holdStop()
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
        recorder.hold()
        recorder.fail(with: CallRecorder.StartError.stopped)
        model.record()
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.stopAndQuit)
        recorder.release()

        try await wait { host.terminations == 1 }
        #expect(meetings.meetings.isEmpty)
    }

    @Test func shuttingDownTheMacIsNeverHeldUp() async throws {
        await load()
        _ = try await startRecording()
        #expect(departure.shouldTerminate(isSystemQuit: true) == .terminateNow)
        #expect(host.questions.isEmpty)

        _ = departure.shouldTerminate(isSystemQuit: false)
        #expect(departure.shouldTerminate(isSystemQuit: true) == .terminateNow)

        #expect(host.questions.count == 1)
        #expect(host.dismissals == 1)
        #expect(host.terminations == 0)
        #expect(recorder.stops == 0)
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

    @Test func theReadyPageGivesWayToTheRecordingThenToItsMeeting() async throws {
        #expect(model.isReady)
        #expect(!model.isOfferedInTheList)
        await load()
        #expect(model.isReady)

        let recording = try await startRecording()
        #expect(!model.isReady)
        #expect(!model.isOfferedInTheList)

        try await stopRecording()
        #expect(meetings.openID == recording.id)
        #expect(!model.isReady)
        #expect(model.isOfferedInTheList)
    }

    @Test func cancellingThePermissionsLeadsBackToTheReadyPage() async throws {
        access.set(.notAsked)
        await load()

        model.record()
        #expect(model.isSettingUp)
        #expect(!model.isReady)

        meetings.closeRecording()
        #expect(model.isReady)
        #expect(access.questions.isEmpty)
    }

    @Test func aStartThatFailsLeadsBackToTheReadyPage() async throws {
        await load()
        recorder.fail(with: CallRecorder.StartError.notEnoughSpace(available: 0))

        model.record()
        #expect(!model.isReady)
        try await wait { model.current == nil }

        #expect(model.isReady)
    }

    @Test func deletingTheLastMeetingDuringARecordingShowsTheRecording() async throws {
        let older = Meeting(title: "Ancienne", createdAt: .now - 3_600, origin: .imported("a.m4a"), duration: 60)
        try await store.create(older)
        await load()
        let recording = try await startRecording()
        meetings.open(older.id)
        #expect(!model.isShown)

        meetings.moveToTrash(older.id)

        #expect(model.isShown)
        #expect(meetings.openID == recording.id)
        await meetings.diskWorkDone(for: older.id)
        try await stopRecording()
    }

    @Test func theReadyPageFollowsTheMicrophoneAndOpensNothing() async throws {
        let (microphones, plug) = AsyncStream.makeStream(of: InputDevice.self)
        let model = RecordingModel(
            meetings: meetings, permissions: RecordingPermissions(access: access.access, defaults: defaults),
            tools: RecordingTools(
                recorder: { [made, recorder] _ in
                    made.withLock { $0 += 1 }
                    return recorder
                }, microphones: { microphones }))
        #expect(RecordingText.voice(through: model.readiness.microphone) == (localized("Your voice"), ""))

        let following = Task { await model.readiness.followTheMicrophone() }
        plug.yield(.connected(name: "Micro du Mac"))
        try await wait { model.readiness.microphone == .connected(name: "Micro du Mac") }
        #expect(RecordingText.voice(through: model.readiness.microphone) == (localized("Your voice"), "Micro du Mac"))

        plug.yield(.missing)
        try await wait { model.readiness.microphone == .missing }
        #expect(RecordingText.voice(through: model.readiness.microphone) == (localized("No microphone"), ""))

        plug.yield(.connected(name: nil))
        try await wait { model.readiness.microphone == .connected(name: nil) }
        #expect(
            RecordingText.voice(through: model.readiness.microphone)
                == (localized("Your voice"), localized("Your Mac’s microphone")))

        plug.finish()
        await following.value
        #expect(made.withLock { $0 } == 0)
        #expect(access.questions.isEmpty)
    }

    @Test func theReadyPageRoundsTheFreeSpaceLikeTheRecording() async {
        let free = OSAllocatedUnfairLock(initialState: Int64?.some(212_450_000_000))
        let model = RecordingModel(
            meetings: meetings, permissions: RecordingPermissions(access: access.access, defaults: defaults),
            tools: RecordingTools(freeSpace: { _ in free.withLock { $0 } }))
        #expect(RecordingText.free(model.readiness.freeSpace).isEmpty)

        await model.readFreeSpace()
        #expect(model.readiness.freeSpace == 212_000_000_000)
        #expect(RecordingText.free(model.readiness.freeSpace) == localized("\(Wording.size(212_450_000_000)) free"))

        free.withLock { $0 = nil }
        await model.readFreeSpace()
        #expect(RecordingText.free(model.readiness.freeSpace).isEmpty)
    }

    @Test func theReadyPageSaysWhatHappensNext() async {
        #expect(RecordingText.nextWhenReady(engines).isEmpty)
        #expect(!RecordingText.lacksAnEngine(engines))

        await engines.load()
        #expect(RecordingText.lacksAnEngine(engines))
        #expect(
            RecordingText.nextWhenReady(engines)
                == localized("Bilby keeps a copy. It needs an engine to be transcribed."))

        _ = addEngine()
        #expect(!RecordingText.lacksAnEngine(engines))
        #expect(RecordingText.nextWhenReady(engines) == RecordingText.next(engines, call: .unnamed))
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
