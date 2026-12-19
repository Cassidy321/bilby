import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyAudio

@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
struct CallRecorderTests {
    private struct Span: Equatable, CustomStringConvertible {
        let track: Recording.Track
        let reason: Recording.Gap.Reason
        let start: Double
        let end: Double?

        init(_ track: Recording.Track, _ reason: Recording.Gap.Reason, _ start: Double, _ end: Double?) {
            self.track = track
            self.reason = reason
            self.start = start
            self.end = end
        }

        init(_ gap: Recording.Gap) {
            self.init(gap.track, gap.reason, rounded(gap.start), gap.end.map(rounded))
        }

        var description: String {
            "\(track.rawValue) \(reason.rawValue) \(start)–\(end.map { "\($0)" } ?? "open")"
        }
    }

    private static let gigabyte: Int64 = 1_000_000_000

    private let timer = ManualTimer(origin: .now(), timebase: .host)
    private let store = MeetingStore(root: Scratch.folder.appending(path: "Meetings"))
    private let log = TapLog()
    private let taps: TapFactory
    private let microphones: MicrophoneFactory
    private let disk = FakeDisk(available: 50 * CallRecorderTests.gigabyte)
    private let sleep = FakeSleep()
    private let access = Flag(true)
    private let speakers = Flag(false)
    private let speakersAnswer = Flag(true)
    private let calls = FakeCalls()

    init() {
        taps = TapFactory(time: TestTime(origin: timer.reading(at: 0)), log: log)
        microphones = MicrophoneFactory(timer: timer, log: log)
    }

    private func recorder(
        silenceGrace: Duration = SystemTrack.silenceGrace, stopsAtCleanup: Bool = true
    ) -> CallRecorder {
        let recorder = CallRecorder(store: store, devices: devices(silenceGrace: silenceGrace))
        if stopsAtCleanup { Scratch.beforeCleanup { try? await recorder.stop() } }
        return recorder
    }

    private func devices(silenceGrace: Duration = SystemTrack.silenceGrace) -> CallDevices {
        let (log, access, microphones, taps, speakers) = (log, access, microphones, taps, speakers)
        return CallDevices(
            availableCapacity: { [disk] _ in await disk.available() }, sleep: sleep, timer: timer,
            wallClock: { TestTime.click },
            microphoneAccess: {
                log.record("access")
                return access.isSet
            },
            microphone: { microphones.make() }, tap: { taps.make() }, ongoingCall: { [calls] in await calls.lookUp() },
            builtInSpeakers: { [speakersAnswer] in
                while !speakersAnswer.isSet { try? await Task.sleep(for: .milliseconds(1)) }
                return speakers.isSet
            }, silenceGrace: silenceGrace)
    }

    private func recording(_ id: UUID) async throws -> Recording {
        try await store.recording(for: id)
    }

    private func gaps(_ id: UUID, _ track: Recording.Track? = nil) async throws -> [Span] {
        try await recording(id).gaps.filter { track == nil || $0.track == track }.map(Span.init)
    }

    private func segments(_ id: UUID, _ track: Recording.Track) async throws -> [Double] {
        try await recording(id).segments.filter { $0.track == track }.map { rounded($0.start) }
    }

    private func samples(of file: String, in id: UUID) throws -> [Int16] {
        try SegmentFile.samples(of: store.url(of: file, for: id))
    }

    private func microphoneRuns(_ count: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("microphone \(count) runs", sourceLocation: sourceLocation) {
            microphones.all.count == count && microphones.last?.isRunning == true
        }
    }

    private func expectSleep(
        at seconds: Double, count: Int = 1, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await eventually("\(count) sleeps until \(seconds) in \(timer.deadlines)", sourceLocation: sourceLocation) {
            timer.sleeps(until: seconds) >= count
        }
    }

    private func tick(to seconds: Double, sourceLocation: SourceLocation = #_sourceLocation) async {
        await nextPublication(sourceLocation: sourceLocation)
        timer.advance(to: seconds)
        await nextPublication(sourceLocation: sourceLocation)
    }

    private func nextPublication(sourceLocation: SourceLocation) async {
        let interval = CallRecorder.publishInterval / .seconds(1)
        await eventually("a publication waits in \(timer.deadlines)", sourceLocation: sourceLocation) {
            let now = timer.now
            return timer.deadlines.contains { $0 > now && $0 <= now + interval + 0.000_1 }
        }
    }

    private func callGapIsClosed(_ id: UUID) async {
        await eventually("the gap of the call is closed") {
            let gaps = try? await gaps(id, .system)
            return gaps?.last.map { $0.end != nil } ?? false
        }
    }

    @Test func refusesToStartBelowTwoGigabytesAndCreatesNothing() async throws {
        disk.set(2 * Self.gigabyte - 1)
        let recorder = recorder()

        await #expect(throws: CallRecorder.StartError.notEnoughSpace(available: 2 * Self.gigabyte - 1)) {
            try await recorder.start(title: "Appel")
        }

        #expect(log.all.isEmpty)
        #expect(try await store.meetings().isEmpty)
        #expect(sleep.taken == 0)
    }

    @Test func aRefusedMicrophoneCreatesNothingAndNeverOpensTheTap() async throws {
        access.set(false)
        let recorder = recorder()

        await #expect(throws: CallRecorder.StartError.microphoneDenied) {
            try await recorder.start(title: "Appel")
        }

        #expect(log.all == ["access"])
        #expect(try await store.meetings().isEmpty)
        #expect(sleep.taken == 0)
    }

    @Test func asksForTheMicrophoneThenCreatesTheMeetingThenStartsTheMicrophoneThenTheTap() async throws {
        let recorder = recorder()

        let id = try await recorder.start(title: "Appel")
        await eventually("the tap starts") { log.count("start") == 1 }

        #expect(log.all == ["access", "microphone", "open", "start"])
        #expect(try await store.meeting(id).origin.kind == .recorded)
        #expect(try await recording(id).segments.isEmpty)
        #expect(sleep.held == 1)
        await #expect(throws: CallRecorder.StartError.alreadyStarted) { try await recorder.start(title: "Appel") }
    }

    @Test func stoppingClosesBothTracksAtTheClickWritesTheReasonAndLetsTheMacSleep() async throws {
        taps.then(
            .init(
                buffers: [.level(0.5, at: 0.2, frames: 100)], lastBuffers: [.level(0.5, at: 0.3, frames: 200)]))
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        await tick(to: 0.4)
        microphones.last?.speak(from: 0.1, to: 0.35, level: 0.25)
        microphones.last?.speakWhileStopping(from: 0.35, to: 0.6, level: 0.25)
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 100 }

        try await recorder.stop()

        let recording = try await recording(id)
        #expect(recording.stopReason == .user)
        #expect(try await segments(id, .microphone) == [0.1])
        #expect(try await segments(id, .system) == [0.2])
        #expect(try samples(of: "microphone-1.caf", in: id).count == 14_400)
        #expect(try samples(of: "system-1.caf", in: id).count == 200)
        #expect(try SegmentFile.dataSize(of: store.url(of: "microphone-1.caf", for: id)) == 4 + 28_800)
        #expect(try SegmentFile.dataSize(of: store.url(of: "system-1.caf", for: id)) == 4 + 400)
        #expect(recording.gaps.isEmpty)
        #expect(sleep.held == 0)
        await eventually("the statuses end") { statuses.isFinished }
        #expect(statuses.last?.phase == .stopped(.user))
        #expect(abs((statuses.last?.duration ?? 0) - 0.4) < 0.000_1)
    }

    @Test func pausingThenResumingLeavesPausedGapsAndOpensNewSegments() async throws {
        taps.then(.init(buffers: [.level(0.5, at: 0.2, frames: 300)]))
        taps.then(.init(buffers: [.level(0.5, at: 5.2, frames: 300)]))
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0.1, to: 1.0)
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 300 }

        await tick(to: 1.0)
        await recorder.pause()
        #expect(sleep.held == 0)
        timer.advance(to: 5.0)
        try await recorder.resume()
        await microphoneRuns(2)
        microphones.last?.speak(from: 5.1, to: 6.0)
        await eventually("the call is written again") { (try? samples(of: "system-2.caf", in: id).count) == 300 }
        await tick(to: 6.0)
        try await recorder.stop()

        #expect(try await segments(id, .microphone) == [0.1, 5.1])
        #expect(try await segments(id, .system) == [0.2, 5.2])
        #expect(
            try await gaps(id) == [
                Span(.microphone, .paused, 1.0, 5.0), Span(.system, .paused, 1.0, 5.0),
            ])
        #expect(try await recording(id).stopReason == .user)
        #expect(sleep.taken == 2)
        #expect(sleep.held == 0)
        #expect(log.count("open") == 2)
    }

    @Test func stoppingWhilePausedEndsTheRecordingWhereItPaused() async throws {
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0, to: 1.0)

        await tick(to: 1.0)
        await recorder.pause()
        timer.advance(to: 9.0)
        try await recorder.stop()

        #expect(try await recording(id).stopReason == .user)
        #expect(try await gaps(id).isEmpty)
        await eventually("the statuses end") { statuses.isFinished }
        #expect(
            statuses.all.contains {
                if case .paused(let since) = $0.phase { abs(since - 1.0) < 0.000_1 } else { false }
            })
        #expect(statuses.last?.phase == .stopped(.user))
        #expect(abs((statuses.last?.duration ?? 0) - 1.0) < 0.000_1)
        #expect(log.count("open") == 1)
    }

    @Test func aNewFormatRestartsTheCallTrackAfterACalmSecondInANewSegment() async throws {
        let change = FakeChange(format: SystemAudioFormat(sampleRate: 500))
        taps.then(.init(buffers: [.level(0.5, at: 0, frames: 100)], change: change))
        taps.then(.init(buffers: [.level(0.25, at: 1.5, frames: 100)]))
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 100 }
        change.happens.set(true)
        await eventually("the first tap fails") { log.count("stop") == 1 }
        await expectSleep(at: 1.0)

        await tick(to: 0.99)
        #expect(log.count("open") == 1)
        await tick(to: 1.0)
        await eventually("the tap opens again") { log.count("start") == 2 }
        await eventually("the call is written again") { (try? samples(of: "system-2.caf", in: id).count) == 100 }
        await callGapIsClosed(id)
        await tick(to: 2.0)
        try await recorder.stop()

        #expect(try await segments(id, .system) == [0, 1.5])
        #expect(try await gaps(id, .system) == [Span(.system, .unavailable, 0.1, 1.0)])
        #expect(Set(try samples(of: "system-2.caf", in: id)) == [8_192])
        #expect(log.count("open") == 2)
        #expect(log.mostOpenTaps == 1)
    }

    @Test func aTapThatKeepsFailingBacksOffAndNeverOpensTwiceAtOnce() async throws {
        for _ in 0..<4 { taps.then(.init(startError: FakeError())) }
        taps.then(.init(buffers: [.level(0.5, at: 15.5, frames: 100)]))
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")

        for (index, next) in [1.0, 3.0, 7.0, 15.0].enumerated() {
            await eventually("attempt \(index + 1) fails") { log.count("stop") == index + 1 }
            await expectSleep(at: next)
            await tick(to: next - 0.01)
            #expect(log.count("open") == index + 1)
            await tick(to: next)
        }
        await eventually("the fifth attempt starts") { log.count("start") == 5 }
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 100 }
        await callGapIsClosed(id)
        await tick(to: 16.0)
        try await recorder.stop()

        #expect(try await gaps(id, .system) == [Span(.system, .unavailable, 0, 15.0)])
        #expect(try await segments(id, .system) == [15.5])
        #expect(log.count("open") == 5)
        #expect(log.mostOpenTaps == 1)
    }

    @Test func stoppingWhileTheTapIsStillStartingReturnsAtOnce() async throws {
        let finishesStarting = Flag(false)
        defer { finishesStarting.set(true) }
        taps.then(.init(buffers: [.level(0.5, at: 0.2, frames: 100)], finishesStarting: finishesStarting))
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await eventually("the tap is starting") { log.count("start") == 1 }

        try await recorder.stop()

        #expect(log.count("stop") == 0)
        #expect(try await recording(id).stopReason == .user)
        finishesStarting.set(true)
        await eventually("the late tap stops") { log.count("stop") >= 1 }
        #expect(try await recording(id).segments.filter { $0.track == .system }.isEmpty)
        #expect(sleep.held == 0)
    }

    @Test func belowTheReserveTheRecordingStopsByItselfWithLowDisk() async throws {
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()

        disk.set(199_000_000)
        await expectSleep(at: 2.0)
        timer.advance(to: 2.0)

        await eventually("the statuses end") { statuses.isFinished }
        #expect(statuses.last?.phase == .stopped(.lowDisk))
        #expect(try await recording(id).stopReason == .lowDisk)
        #expect(sleep.held == 0)
    }

    @Test func eightHundredMegabytesBeforeTheStopItWarnsAndKeepsRecording() async throws {
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        _ = try await recorder.start(title: "Appel")
        await microphoneRuns()

        disk.set(999_000_000)
        await expectSleep(at: 2.0)
        await tick(to: 2.0)
        await expectSleep(at: 4.0)
        await tick(to: 2.05)
        await eventually("the free space is published") { statuses.last?.availableCapacity == 999_000_000 }

        let alerts = statuses.last?.alerts ?? []
        #expect(statuses.last?.phase == .recording)
        #expect(statuses.last?.availableCapacity == 999_000_000)
        #expect(alerts.contains { if case .lowDisk(999_000_000, _) = $0 { true } else { false } })
        disk.set(1_001_000_000)
        await tick(to: 4.0)
        await expectSleep(at: 6.0)
        await tick(to: 4.05)
        await eventually("the warning goes away") { statuses.last?.alerts.isEmpty == true }
    }

    @Test func theStatusCarriesDurationBytesLevelsAndAlertsAtMostTwentyTimesASecond() async throws {
        taps.then(.init(buffers: [.level(0.5, at: 0.05, frames: 1_000)]))
        speakers.set(true)
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0.05, to: 1.0, level: 0.25)
        await expectSleep(at: 2.0)

        for step in 1...100 { await tick(to: Double(step) / 100) }
        #expect(statuses.all.count <= 21)
        await eventually("both tracks are written") {
            (try? samples(of: "microphone-1.caf", in: id).count) == 45_600
                && (try? samples(of: "system-1.caf", in: id).count) == 1_000
        }
        await tick(to: 2.0)
        await expectSleep(at: 4.0)
        await eventually("the levels are published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.callLevel ?? 0 > 0 && statuses.last?.microphoneLevel ?? 0 > 0
                && statuses.last?.alerts.isEmpty == false
        }
        await eventually("the duration is published") { abs((statuses.last?.duration ?? 0) - timer.now) < 0.000_1 }

        let last = try #require(statuses.last)
        #expect(last.bytesWritten > 2 * 45_600)
        #expect(abs((last.microphoneLevel ?? 0) - 0.25) < 0.001)
        #expect(abs((last.callLevel ?? 0) - 0.5) < 0.001)
        #expect(last.microphone == .recording)
        #expect(last.alerts == [.builtInSpeakers])
    }

    @Test func aMicrophoneThatComesBackIsReportedAsChanged() async throws {
        microphones.areCalled("Earbuds")
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        _ = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0.1, to: 1.0)
        await tick(to: 1.0)
        await eventually("the microphone records") { await recorder.microphoneState == .recording }
        #expect(statuses.last?.microphoneName == nil || statuses.last?.microphoneName == "Earbuds")
        microphones.last?.isCalled("Built-in microphone")
        microphones.last?.changeConfiguration()
        await expectSleep(at: 2.0, count: 2)
        await eventually("the interruption is known") {
            if case .interrupted = await recorder.microphoneState { true } else { false }
        }
        await tick(to: 2.0)
        await eventually("the microphone restarts") {
            microphones.last?.starts.count == 2 && microphones.last?.isRunning == true
        }
        microphones.last?.speak(from: 2.05, to: 2.5)
        await eventually("the microphone records again") { await recorder.microphoneState == .recording }
        await tick(to: 2.5)
        await tick(to: 2.55)
        await eventually("the change is published") { statuses.last?.alerts.isEmpty == false }

        let change = statuses.last?.alerts.compactMap { alert -> (at: Double, interruption: Double)? in
            guard case .microphoneChanged(let at, let interruption, let old, let new) = alert else { return nil }
            #expect(old == "Earbuds")
            #expect(new == "Built-in microphone")
            return (at, interruption)
        }
        #expect(statuses.last?.microphoneName == "Built-in microphone")
        #expect(change?.count == 1)
        #expect(abs((change?.first?.at ?? 0) - 1.0) < 0.000_1)
        #expect((0.999...1.501).contains(change?.first?.interruption ?? 0))
    }

    private func silentCall(
        _ call: OngoingCall?, silenceGrace: Duration = .seconds(45)
    ) async throws -> (recorder: CallRecorder, statuses: StreamLog<CallStatus>) {
        calls.set(call)
        let recorder = recorder(silenceGrace: silenceGrace)
        let statuses = StreamLog(recorder.statuses)
        try await recorder.start(title: "Appel")
        await microphoneRuns()
        await eventually("the tap starts") { log.count("start") == 1 }
        return (recorder, statuses)
    }

    private func hearsNothing(_ status: CallStatus?) -> Bool {
        status?.alerts.contains(.heardNothingFromTheCall) == true
    }

    @Test func theMeetingTakesTheIdentifierOfTheCaller() async throws {
        let id = UUID()

        #expect(try await recorder().start(title: "Appel", id: id) == id)

        #expect(try await store.meeting(id).title == "Appel")
    }

    @Test func theAppOfTheCallIsInTheStatusAndLookedUpOnce() async throws {
        let (_, statuses) = try await silentCall(FakeCalls.zoom)
        await eventually("the app is published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.callApp?.name == "Zoom"
        }

        for seconds in stride(from: 2.0, through: 8.0, by: 2.0) { await tick(to: seconds) }

        #expect(statuses.last?.isInCall == true)
        #expect(calls.lookups == 1)
    }

    @Test func anAppThatJoinsLaterIsFound() async throws {
        let (_, statuses) = try await silentCall(nil)
        await expectSleep(at: 2.0, count: 2)
        await tick(to: 1.0)
        await eventually("the status is published") { statuses.last != nil }
        #expect(statuses.last?.isInCall == false)
        #expect(statuses.last?.callApp == nil)

        calls.set(FakeCalls.unnamed)
        await tick(to: 2.0)
        await eventually("the call is published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.isInCall == true
        }
        #expect(statuses.last?.callApp == nil)

        calls.set(FakeCalls.zoom)
        await eventually("the app is published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.callApp?.name == "Zoom"
        }
    }

    @Test func anAppThatLetsGoOfTheMicrophoneIsStillTheCall() async throws {
        let (recorder, statuses) = try await silentCall(FakeCalls.unnamed)
        await eventually("the call is found") { await recorder.callSince == 0 }
        calls.set(nil)
        await expectSleep(at: 2.0, count: 2)

        await tick(to: 2.0)
        await eventually("the call is looked up again") { calls.lookups >= 2 }
        await tick(to: 45.0)
        await tick(to: 45.05)

        await eventually("the silence is published") { hearsNothing(statuses.last) }
        #expect(statuses.last?.isInCall == true)
    }

    @Test func nothingHeardIsOnlySaidDuringACall() async throws {
        let (_, statuses) = try await silentCall(nil)

        await tick(to: 100.0)
        await tick(to: 100.05)

        await eventually("the duration is published") { statuses.last?.duration ?? 0 > 100 }
        #expect(!hearsNothing(statuses.last))
    }

    @Test func aCallWithoutANameStillWarnsWhenNothingIsHeard() async throws {
        let (recorder, statuses) = try await silentCall(FakeCalls.unnamed)
        await eventually("the call is found") { await recorder.callSince == 0 }

        await tick(to: 45.0)
        await tick(to: 45.05)

        await eventually("the silence is published") { hearsNothing(statuses.last) }
        #expect(statuses.last?.callApp == nil)
    }

    @Test func aCallJoinedLateHasFortyFiveSecondsToBeHeard() async throws {
        let (recorder, statuses) = try await silentCall(nil)
        await expectSleep(at: 2.0, count: 2)
        await tick(to: 60.0)
        await expectSleep(at: 62.0, count: 2)
        calls.set(FakeCalls.zoom)
        await tick(to: 62.0)
        await eventually("the call is found") { await recorder.callSince != nil }
        #expect(abs((await recorder.callSince ?? 0) - 62) < 0.001)

        await tick(to: 106.9)
        await tick(to: 106.95)
        await eventually("the duration is published") { statuses.last?.duration ?? 0 > 106.94 }
        #expect(!hearsNothing(statuses.last))
        await tick(to: 107.05)

        await eventually("the silence is published") { hearsNothing(statuses.last) }
    }

    private func heardNothingIsSaved(_ id: UUID) async -> Bool {
        (try? await recording(id).heardNothingFromTheCall) == true
    }

    @Test func aCallNeverHeardIsSavedAsSoonAsItIsSaidAndKeptAtTheStop() async throws {
        let (recorder, statuses) = try await silentCall(FakeCalls.zoom)
        await eventually("the call is found") { await recorder.callSince == 0 }
        await eventually("the meeting is published") { statuses.last != nil }
        let id = try #require(statuses.last?.meeting)
        await tick(to: 44.9)
        await tick(to: 44.95)
        #expect(await !heardNothingIsSaved(id))

        await tick(to: 45.0)
        await tick(to: 45.05)

        await eventually("the silence is saved") { await heardNothingIsSaved(id) }
        #expect(try await recording(id).stopReason == nil)
        try await recorder.stop()
        #expect(try await recording(id).stopReason == .user)
        #expect(await heardNothingIsSaved(id))
    }

    @Test(arguments: [44.9, 100.0]) func onlyACallSilentForItsWholeGraceIsSavedAsNeverHeard(
        stop: Double
    ) async throws {
        let (recorder, statuses) = try await silentCall(stop > 45 ? nil : FakeCalls.zoom)
        await eventually("the meeting is published") { statuses.last != nil }
        let id = try #require(statuses.last?.meeting)

        await tick(to: stop)
        await tick(to: stop + 0.01)
        try await recorder.stop()

        #expect(try await recording(id).stopReason == .user)
        #expect(await !heardNothingIsSaved(id))
    }

    @Test func aCallHeardAfterTheAlertIsNoLongerSavedAsNeverHeard() async throws {
        let someoneSpeaks = Flag(false)
        taps.then(
            .init(buffers: [.level(0, at: 0, frames: 100), .level(0.25, at: 50, frames: 100, once: someoneSpeaks)]))
        let (recorder, statuses) = try await silentCall(FakeCalls.zoom)
        await eventually("the meeting is published") { statuses.last != nil }
        let id = try #require(statuses.last?.meeting)
        await tick(to: 45.0)
        await tick(to: 45.05)
        await eventually("the silence is saved") { await heardNothingIsSaved(id) }

        someoneSpeaks.set(true)

        await eventually("the sound is saved") {
            await tick(to: timer.now + 0.05)
            return (try? await recording(id).heardNothingFromTheCall) == false
        }
        try await recorder.stop()
        #expect(await !heardNothingIsSaved(id))
    }

    @Test func mutingLeavesAGapAndTheCallGoesOn() async throws {
        taps.then(.init(buffers: [.level(0.5, at: 0.2, frames: 300)]))
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0, to: 1.0)
        await tick(to: 1.0)

        await recorder.mute()
        microphones.last?.speak(from: 1.0, to: 2.0)
        await eventually("the microphone is muted") { await recorder.microphoneState.isMuted }
        await tick(to: 2.0)
        await eventually("the mute and the call are published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.microphone.isMuted == true && statuses.last?.callLevel != nil
        }
        #expect(statuses.last?.phase == .recording)
        #expect(statuses.last?.microphoneLevel == nil)
        let back = timer.now
        await recorder.unmute()
        microphones.last?.speak(from: back, to: back + 1)
        await tick(to: back + 1)
        try await recorder.stop()

        #expect(try await gaps(id) == [Span(.microphone, .muted, 1.0, rounded(back))])
        #expect(try await segments(id, .microphone) == [0, rounded(back)])
        #expect(try samples(of: "microphone-1.caf", in: id).count == 48_000)
        #expect(try samples(of: "microphone-2.caf", in: id).count == 48_000)
        #expect(try samples(of: "system-1.caf", in: id).count == 300)
    }

    @Test func muteSurvivesAStopThatIsTakenBack() async throws {
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0, to: 1.0)
        timer.advance(to: 1.0)
        await recorder.mute()
        microphones.last?.speak(from: 1.0, to: 2.0)
        timer.advance(to: 2.0)
        await recorder.pause()
        timer.advance(to: 5.0)

        try await recorder.resume()
        await microphoneRuns(2)
        microphones.last?.speak(from: 5.0, to: 6.0)
        await eventually("the microphone is still muted") { await recorder.microphoneState.isMuted }
        timer.advance(to: 6.0)
        await recorder.unmute()
        microphones.last?.speak(from: 6.0, to: 7.0)
        timer.advance(to: 7.0)
        try await recorder.stop()

        #expect(
            try await gaps(id, .microphone) == [
                Span(.microphone, .muted, 1.0, 2.0), Span(.microphone, .paused, 2.0, 5.0),
                Span(.microphone, .muted, 5.0, 6.0),
            ])
        #expect(try await segments(id, .microphone) == [0, 6.0])
    }

    @Test func mutingDuringThePauseHoldsAtTheResume() async throws {
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0, to: 1.0)
        timer.advance(to: 1.0)
        await recorder.pause()
        await recorder.mute()
        timer.advance(to: 2.0)

        try await recorder.resume()
        await microphoneRuns(2)
        microphones.last?.speak(from: 2.0, to: 3.0)
        timer.advance(to: 3.0)
        try await recorder.stop()

        #expect(try await segments(id, .microphone) == [0])
        #expect(
            try await gaps(id, .microphone) == [
                Span(.microphone, .paused, 1.0, 2.0), Span(.microphone, .muted, 2.0, 3.0),
            ])
    }

    @Test func aMuteShowsAtOnceEvenDuringThePause() async throws {
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        try await recorder.start(title: "Appel")
        await microphoneRuns()

        await recorder.mute()
        await eventually("the mute is published") { statuses.last?.isMuted == true }
        await recorder.pause()
        await recorder.unmute()
        await eventually("the end of the mute is published") { statuses.last?.isMuted == false }
        await recorder.mute()
        await eventually("the second mute is published") { statuses.last?.isMuted == true }

        #expect(statuses.last?.phase != .recording)
    }

    @Test func mutingWhileTheMicrophoneHangsNeverHoldsUpTheStop() async throws {
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        try await recorder.start(title: "Appel")
        await microphoneRuns()
        await eventually("the tap starts") { log.count("start") == 1 }
        let microphone = try #require(microphones.last)
        microphone.finishesStopping.set(false)
        defer { microphone.finishesStopping.set(true) }
        microphone.changeConfiguration()

        await recorder.mute()
        let stopping = Task { try await recorder.stop() }

        await eventually("the stop is published") { statuses.last?.phase == .stopped(.user) }
        await eventually("the tap stops") { log.count("stop") >= 1 }
        microphone.finishesStopping.set(true)
        try await stopping.value
    }

    @Test func aSpeakerReadThatHangsNeitherFreezesTheStatusNorDelaysTheMute() async throws {
        speakersAnswer.set(false)
        defer { speakersAnswer.set(true) }
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0, to: 2.0)
        await expectSleep(at: 2.0)
        await tick(to: 2.0)
        await expectSleep(at: 4.0)
        await tick(to: 2.05)
        await eventually("the duration is published") { abs((statuses.last?.duration ?? 0) - 2.05) < 0.000_1 }

        await recorder.mute()
        microphones.last?.speak(from: 2.0, to: 3.0)
        await tick(to: 3.0)
        try await recorder.stop()

        #expect(try await gaps(id, .microphone) == [Span(.microphone, .muted, 2.05, 3.0)])
    }

    @Test func anAppThatOnlyListensLeavesTheNameToTheOneThatAlsoPlaysSound() async throws {
        let notes = OngoingCall(app: CallApp(name: "Notes Taker"), playsSound: false)
        let (_, statuses) = try await silentCall(notes)
        await eventually("the first app is published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.callApp?.name == "Notes Taker"
        }

        calls.set(FakeCalls.zoom)
        await eventually("the app of the call is published") {
            await tick(to: timer.now + 0.05)
            return statuses.last?.callApp?.name == "Zoom"
        }

        let lookups = calls.lookups
        calls.set(notes)
        await tick(to: timer.now + 2)
        await tick(to: timer.now + 2)
        #expect(statuses.last?.callApp?.name == "Zoom")
        #expect(calls.lookups == lookups)
    }

    @Test func askingForTheCallAudioAsksForTheMicrophoneFirst() async throws {
        await CallAudioAccess.ask(devices: devices())

        #expect(log.all == ["access", "open", "start", "stop"])
        #expect(log.openTaps == 0)
        #expect(try await store.meetings().isEmpty)
    }

    @Test func askingWithoutTheMicrophoneStillAsksForTheCallAudio() async {
        access.set(false)
        taps.then(.init(startError: FakeError()))

        await CallAudioAccess.ask(devices: devices())

        #expect(log.all == ["access", "open", "start", "stop"])
        #expect(log.openTaps == 0)
    }

    @Test func aRunningRecordingIsNeverAssembled() async throws {
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        microphones.last?.speak(from: 0.1, to: 1.0)
        await tick(to: 1.0)
        await eventually("one second is written") { (try? samples(of: "microphone-1.caf", in: id).count) == 43_200 }

        await #expect(throws: RecordingAssemblyError.inUse) {
            try await RecordingAssembler(store: store).assemble(id)
        }
        #expect(try await recording(id).stopReason == nil)

        await recorder.pause()
        await #expect(throws: RecordingAssemblyError.inUse) {
            try await RecordingAssembler(store: store).assemble(id)
        }

        timer.advance(to: 5.0)
        try await recorder.resume()
        try await recorder.stop()
        #expect(try await recording(id).stopReason == .user)
        let assembled = try await RecordingAssembler(store: store).assemble(id)
        #expect(abs(assembled.duration - 1) < 0.01)
    }

    @Test func aMicrophoneThatNeverStartsIsReportedLostWhileTheCallIsRecorded() async throws {
        microphones.failEveryStart()
        taps.then(.init(buffers: [.level(0.5, at: 0.2, frames: 100)]))
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        let id = try await recorder.start(title: "Appel")
        await eventually("the first start fails") { microphones.last?.starts.count == 1 }
        await expectSleep(at: 1.0)
        await tick(to: 1.0)
        await eventually("the second start fails") { microphones.last?.starts.count == 2 }
        await expectSleep(at: 3.0)
        await tick(to: 3.0)
        await eventually("the third start fails") { microphones.last?.starts.count == 3 }
        await eventually("the microphone is lost") { await recorder.microphoneState == .lost(since: 0) }
        await tick(to: 3.05)

        await eventually("the loss is published") {
            statuses.last?.alerts.contains(.microphoneLost(since: 0)) == true
        }
        #expect(statuses.last?.microphoneLevel == nil)
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 100 }
    }

    @Test func nothingHeardIsReportedEvenWhileTheTapStillWaitsToStart() async throws {
        let finishesStarting = Flag(false)
        defer { finishesStarting.set(true) }
        taps.then(.init(finishesStarting: finishesStarting))
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        _ = try await recorder.start(title: "Appel")
        await eventually("the tap is starting") { log.count("start") == 1 }
        await eventually("the call is found") { await recorder.callSince == 0 }

        await tick(to: 45.0)
        await tick(to: 45.05)

        await eventually("the silence is published") {
            statuses.last?.alerts.contains(.heardNothingFromTheCall) == true
        }
    }

    @Test func aStopDuringTheStartNeverOpensTheMicrophone() async throws {
        let recorder = recorder()
        disk.hang()
        let starting = Task { try await recorder.start(title: "Appel") }
        await eventually("the free space query hangs") { disk.isHanging }

        let stopping = Task { try await recorder.stop() }
        await eventually("the stop is asked") { await recorder.isStopAsked }
        disk.release()

        await #expect(throws: CallRecorder.StartError.stopped) { try await starting.value }
        try await stopping.value
        #expect(log.count("microphone") == 0)
        #expect(log.count("open") == 0)
        #expect(try await store.meetings().isEmpty)
    }

    @Test func aFreeSpaceQueryThatHangsNeverFreezesTheStatus() async throws {
        let recorder = recorder()
        let statuses = StreamLog(recorder.statuses)
        _ = try await recorder.start(title: "Appel")
        await microphoneRuns()
        disk.hang()
        await expectSleep(at: 2.0)

        await tick(to: 2.0)
        await eventually("the free space query hangs") { disk.isHanging }
        await tick(to: 2.05)
        await tick(to: 2.1)

        await eventually("the duration is published") { abs((statuses.last?.duration ?? 0) - 2.1) < 0.000_1 }
        disk.release()
    }

    @Test func silenceFromTheStartIsReportedAsNothingHeardFromTheCall() async throws {
        let recorder = recorder(silenceGrace: .milliseconds(100))
        let statuses = StreamLog(recorder.statuses)
        _ = try await recorder.start(title: "Appel")
        await eventually("the tap starts") { log.count("start") == 1 }
        await eventually("the call is found") { await recorder.callSince == 0 }

        await tick(to: 0.05)
        await tick(to: 0.1)

        await eventually("the silence is published") {
            statuses.last?.alerts.contains(.heardNothingFromTheCall) == true
        }
    }

    @Test func aRecorderLetGoWithoutAStopStopsBothCapturesAndLetsTheMacSleep() async throws {
        var recorder: CallRecorder? = recorder(stopsAtCleanup: false)
        _ = try await recorder?.start(title: "Appel")
        await microphoneRuns()
        await eventually("the tap starts") { log.count("start") == 1 }

        recorder = nil

        await eventually("the microphone shuts down") { microphones.last?.shutDowns == 1 }
        await eventually("the tap stops") { log.count("stop") >= 1 }
        #expect(sleep.held == 0)
    }

    @Test func aCallLookupThatHangsNeitherFreezesTheStatusNorHoldsTheRecorder() async throws {
        calls.answers.set(false)
        defer { calls.answers.set(true) }
        var recorder: CallRecorder? = recorder(stopsAtCleanup: false)
        let statuses = StreamLog(try #require(recorder).statuses)
        _ = try await recorder?.start(title: "Appel")
        await microphoneRuns()
        await eventually("the lookup hangs") { calls.lookups == 1 }
        await tick(to: 1.0)
        await tick(to: 1.05)
        await eventually("the duration is published") { statuses.last?.duration ?? 0 > 1.04 }

        recorder = nil

        await eventually("the microphone shuts down") { microphones.last?.shutDowns == 1 }
        #expect(sleep.held == 0)
    }

    @Test func theMacMaySleepAgainEvenWhenTheStopCannotBeWritten() async throws {
        let recorder = recorder()
        let id = try await recorder.start(title: "Appel")
        await microphoneRuns()
        let folder = store.folder(for: id).path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        await #expect(throws: (any Error).self) { try await recorder.stop() }

        #expect(sleep.taken == 1)
        #expect(sleep.held == 0)
    }
}

extension MicrophoneState {
    fileprivate var isMuted: Bool {
        if case .muted = self { true } else { false }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
struct SystemTrackTests {
    private let timer = ManualTimer(origin: .now(), timebase: .host)
    private let store = MeetingStore(root: Scratch.folder.appending(path: "Meetings"))
    private let log = TapLog()
    private let time: TestTime
    private let taps: TapFactory

    init() {
        time = TestTime(origin: timer.reading(at: 0))
        taps = TapFactory(time: time, log: log)
    }

    private func track(timer: any RecordingTimer) async throws -> SystemTrack {
        let recording = Recording(startedAt: time.clock.startedAt)
        let meeting = Meeting.recorded(recording, title: "Appel")
        try await store.create(meeting, recording: recording)
        let track = SystemTrack(
            store: store, meeting: meeting.id, clock: time.clock, timer: timer, silenceGrace: .seconds(45),
            makeTap: { [taps] in taps.make() })
        Scratch.beforeCleanup { await track.stop(at: 0) }
        return track
    }

    @Test func onlySilenceForFortyFiveSecondsIsNothingHeardUntilASound() async throws {
        let someoneSpeaks = Flag(false)
        taps.then(
            .init(buffers: [.level(0, at: 0, frames: 100), .level(0.25, at: 50, frames: 100, once: someoneSpeaks)]))
        let track = try await track(timer: timer)
        await track.start()
        await eventually("the silence is measured") { await track.snapshot.level == 0 }

        timer.advance(to: 44.9)
        #expect(await track.snapshot.heardNothing == false)
        timer.advance(to: 45)
        #expect(await track.snapshot.heardNothing == true)
        someoneSpeaks.set(true)
        await eventually("the sound is heard") { await track.snapshot.heardNothing == false }
        #expect(await track.snapshot.level != nil)
    }

    @Test func aSoundBeforeTheGraceMeansNothingIsEverReported() async throws {
        taps.then(.init(buffers: [.level(0.25, at: 0, frames: 100)]))
        let track = try await track(timer: timer)
        await track.start()
        await eventually("the sound is heard") { await track.snapshot.level != nil }

        timer.advance(to: 120)

        #expect(await track.snapshot.heardNothing == false)
    }

    private struct Silent {
        let track: SystemTrack
        let meeting: UUID
        let change: FakeChange
        let soundIsBack: Flag
        let finishesStopping: Flag
    }

    private func silentTrack() async throws -> Silent {
        let zeros = (0..<6).map { index in
            FakeBuffer.level(0, at: 0.5 + Double(index), frames: 1_000, once: Flag(false))
        }
        let silent = Silent(
            track: try await track(timer: timer), meeting: try #require(try await store.meetings().first?.id),
            change: FakeChange(format: SystemAudioFormat(sampleRate: 500)), soundIsBack: Flag(false),
            finishesStopping: Flag(true))
        taps.then(
            .init(
                buffers: [.level(0.5, at: 0, frames: 500)] + zeros
                    + [.level(0.5, at: 6.5, frames: 500, once: silent.soundIsBack)], change: silent.change,
                finishesStopping: silent.finishesStopping))
        await silent.track.start()
        for (index, buffer) in zeros.enumerated() {
            await expectSamples(500 + index * 1_000, of: "system-1.caf", in: silent)
            buffer.once?.set(true)
        }
        await expectSamples(6_500, of: "system-1.caf", in: silent)
        await expectSleep(until: 5.5)
        return silent
    }

    private func samples(of file: String, in silent: Silent) throws -> [Int16] {
        try SegmentFile.samples(of: store.url(of: file, for: silent.meeting))
    }

    private func expectSamples(
        _ count: Int, of file: String, in silent: Silent, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await eventually("\(file) holds \(count) samples", sourceLocation: sourceLocation) {
            (try? samples(of: file, in: silent).count) == count
        }
    }

    private func expectSleep(until seconds: Double, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("a sleep until \(seconds) in \(timer.deadlines)", sourceLocation: sourceLocation) {
            timer.sleeps(until: seconds) > 0
        }
    }

    private func expectTaps(
        opened: Int, open: Int, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await eventually("\(opened) taps opened, \(open) still open", sourceLocation: sourceLocation) {
            log.count("open") == opened && log.openTaps == open
        }
    }

    @Test func aTapThatWentSilentIsReplacedByOneThatHearsWithoutAGap() async throws {
        let silent = try await silentTrack()
        taps.then(.init(buffers: [.level(0, at: 5.5, frames: 500), .level(0.25, at: 6, frames: 1_000)]))

        timer.advance(to: 5.4)
        #expect(log.count("open") == 1)
        timer.advance(to: 5.5)
        await expectSleep(until: 6.5)
        timer.advance(to: 6.5)
        await expectSamples(1_000, of: "system-2.caf", in: silent)
        await expectTaps(opened: 2, open: 1)

        #expect(await silent.track.snapshot.isRecording)
        await eventually("the new tap gives the level") { await silent.track.snapshot.level ?? 0 > 0.2 }
        await silent.track.stop(at: 7)
        let recording = try await store.recording(for: silent.meeting)
        #expect(recording.segments.map { rounded($0.start) } == [0, 6])
        #expect(recording.gaps.isEmpty)
        #expect(
            try samples(of: "system-1.caf", in: silent)
                == [Int16](repeating: 16_384, count: 500) + [Int16](repeating: 0, count: 5_500))
        #expect(Set(try samples(of: "system-2.caf", in: silent)) == [8_192])
        #expect(log.openTaps == 0)
    }

    @Test func aRealSilenceOnlyCostsTrialsThatComeLessAndLessOften() async throws {
        let silent = try await silentTrack()

        var opens = 5.5
        for (index, wait) in [1.0, 2, 4, 8, 16, 30, 30].enumerated() {
            await expectSleep(until: opens)
            #expect(log.count("open") == index + 1)
            timer.advance(to: opens)
            await expectSleep(until: opens + 10)
            await expectTaps(opened: index + 2, open: 2)
            timer.advance(to: opens + 10)
            await expectTaps(opened: index + 2, open: 1)
            opens += 10 + wait
        }

        let snapshot = await silent.track.snapshot
        #expect(snapshot.isRecording)
        #expect(!snapshot.heardNothing)
        let recording = try await store.recording(for: silent.meeting)
        #expect(recording.segments.count == 1)
        #expect(recording.gaps.isEmpty)
        #expect(try samples(of: "system-1.caf", in: silent).count == 6_500)
    }

    @Test func aSoundThatComesBackToBothTapsKeepsTheFirstOne() async throws {
        let silent = try await silentTrack()
        taps.then(.init(buffers: [.level(0, at: 5.5, frames: 993), .level(0.5, at: 6.493, frames: 507)]))

        timer.advance(to: 5.5)
        await expectSleep(until: 6.5)
        silent.soundIsBack.set(true)
        await expectTaps(opened: 2, open: 1)
        timer.advance(to: 30)

        await expectSamples(7_000, of: "system-1.caf", in: silent)
        #expect(await silent.track.snapshot.isRecording)
        #expect(timer.deadlines.isEmpty)
        #expect(log.count("open") == 2)
        let recording = try await store.recording(for: silent.meeting)
        #expect(recording.segments.count == 1)
        #expect(recording.gaps.isEmpty)
    }

    @Test func aSilenceShorterThanFiveSecondsOpensNothing() async throws {
        let silent = try await silentTrack()

        silent.soundIsBack.set(true)
        await eventually("the trial is called off") { timer.sleeps(until: 5.5) == 0 }
        timer.advance(to: 60)

        #expect(log.count("open") == 1)
        #expect(log.openTaps == 1)
    }

    @Test func stoppingWhileATrialTapIsStillStartingReturnsAtOnceAndReleasesIt() async throws {
        let finishesStarting = Flag(false)
        defer { finishesStarting.set(true) }
        let silent = try await silentTrack()
        taps.then(.init(buffers: [.level(0.25, at: 6, frames: 100)], finishesStarting: finishesStarting))
        timer.advance(to: 5.5)
        await eventually("the trial tap is starting") { log.count("start") == 2 }

        await silent.track.stop(at: 6)
        #expect(log.openTaps == 1)
        finishesStarting.set(true)

        await expectTaps(opened: 2, open: 0)
        let recording = try await store.recording(for: silent.meeting)
        #expect(recording.segments.count == 1)
        #expect(recording.gaps.isEmpty)
    }

    @Test func stoppingWhileATrialTapListensReleasesBoth() async throws {
        let silent = try await silentTrack()
        timer.advance(to: 5.5)
        await expectSleep(until: 15.5)

        await silent.track.stop(at: 6)

        await expectTaps(opened: 2, open: 0)
        await eventually("nothing waits any more") { timer.deadlines.isEmpty }
        #expect(try await store.recording(for: silent.meeting).segments.count == 1)
    }

    @Test func neitherTheNewTapNorTheStopWaitsForTheSilentTapToClose() async throws {
        let silent = try await silentTrack()
        taps.then(.init(buffers: [.level(0.25, at: 6, frames: 1_000)]))
        silent.finishesStopping.set(false)
        defer { silent.finishesStopping.set(true) }
        timer.advance(to: 5.5)
        await expectSleep(until: 6.5)
        timer.advance(to: 6.5)

        await expectSamples(1_000, of: "system-2.caf", in: silent)
        await silent.track.stop(at: 7)

        #expect(try samples(of: "system-1.caf", in: silent).count == 6_000)
        #expect(try await store.recording(for: silent.meeting).gaps.isEmpty)
        #expect(log.openTaps == 1)
        silent.finishesStopping.set(true)
        await expectTaps(opened: 2, open: 0)
    }

    @Test(arguments: [0, 20, 30, 40]) func stoppingAroundTheTakeOverNeverLosesWhatTheNewTapHeard(_ hops: Int)
        async throws
    {
        let silent = try await silentTrack()
        taps.then(.init(buffers: [.level(0.25, at: 6, frames: 1_000)]))
        timer.advance(to: 5.5)
        await expectSleep(until: 6.5)
        timer.advance(to: 6.5)
        for _ in 0..<hops { await Task.yield() }

        await silent.track.stop(at: 6.8)

        await expectTaps(opened: 2, open: 0)
        let kept = try samples(of: "system-1.caf", in: silent).count
        let heard = try? samples(of: "system-2.caf", in: silent)
        #expect(
            (kept == 6_500 && heard == nil) || (kept == 6_000 && heard == [Int16](repeating: 8_192, count: 800)))
        #expect(try await store.recording(for: silent.meeting).gaps.isEmpty)
    }

    @Test func pausingDuringATrialReleasesItAndResumingOpensOneTap() async throws {
        let silent = try await silentTrack()
        timer.advance(to: 5.5)
        await expectSleep(until: 15.5)

        await silent.track.pause(at: 6)
        await expectTaps(opened: 2, open: 0)
        await silent.track.start()

        await expectTaps(opened: 3, open: 1)
        timer.advance(to: 30)
        #expect(log.count("open") == 3)
    }

    @Test func aNewFormatDuringATrialReleasesItAndReopensTheTrackAsUsual() async throws {
        let silent = try await silentTrack()
        timer.advance(to: 5.5)
        await expectSleep(until: 15.5)

        silent.change.happens.set(true)
        await expectTaps(opened: 2, open: 0)
        await expectSleep(until: 6.5)
        timer.advance(to: 6.5)
        await expectTaps(opened: 3, open: 1)

        #expect(try await store.recording(for: silent.meeting).gaps.map(\.reason) == [.unavailable])
    }

    @Test func aTrialTapThatCannotStartLeavesNoTraceAndIsTriedAgain() async throws {
        let silent = try await silentTrack()
        taps.then(.init(startError: FakeError()))
        taps.then(.init(buffers: [.level(0.25, at: 6, frames: 500)]))

        timer.advance(to: 5.5)
        await expectSleep(until: 6.5)
        await expectTaps(opened: 2, open: 1)
        timer.advance(to: 6.5)
        await expectSleep(until: 7.5)
        timer.advance(to: 7.5)

        await expectSamples(500, of: "system-2.caf", in: silent)
        await expectTaps(opened: 3, open: 1)
        #expect(try await store.recording(for: silent.meeting).gaps.isEmpty)
    }

    @Test func anOpenWhoseWaitEndedJustBeforeAPauseNeverRunsBesideTheNextOne() async throws {
        let change = FakeChange(format: SystemAudioFormat(sampleRate: 500))
        change.happens.set(true)
        taps.then(.init(buffers: [.level(0.5, at: 0, frames: 100)], change: change))
        let finishesStarting = Flag(false)
        defer { finishesStarting.set(true) }
        taps.then(.init(finishesStarting: finishesStarting))
        let gate = GateTimer(timer)
        let track = try await track(timer: gate)

        await track.start()
        await eventually("the first tap fails and its retry waits") { gate.isWaiting }
        await track.pause(at: 0.5)
        await track.start()
        await eventually("the second tap is starting") { log.count("start") == 2 }
        gate.release()
        try await Task.sleep(for: .milliseconds(100))

        #expect(log.mostOpenTaps == 1)
        #expect(log.count("open") == 2)
        finishesStarting.set(true)
        await track.stop(at: 1)
    }
}
