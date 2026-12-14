import AVFoundation
import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyAudio

@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
struct MicrophoneCaptureTests {
    private struct Span: Equatable, CustomStringConvertible {
        let reason: Recording.Gap.Reason
        let start: Double
        let end: Double?

        init(_ reason: Recording.Gap.Reason, _ start: Double, _ end: Double?) {
            self.reason = reason
            self.start = start
            self.end = end
        }

        init(_ gap: Recording.Gap) {
            self.init(gap.reason, rounded(gap.start), gap.end.map(rounded))
        }

        var description: String {
            "\(reason.rawValue) \(start)–\(end.map { "\($0)" } ?? "open")"
        }
    }

    private let timer = ManualTimer()
    private let source: FakeMicrophone
    private let store = MeetingStore(root: Scratch.folder.appending(path: "Meetings"))
    private let meeting = UUID()
    private let capture: MicrophoneCapture
    private let log: StreamLog<MicrophoneState>

    init() async throws {
        source = FakeMicrophone(timer: timer)
        let clock = RecordingClock(
            clickedAt: Date(timeIntervalSince1970: 1_797_244_927), reading: timer.reading(),
            timebase: ManualTimer.timebase)
        let recording = Recording(startedAt: clock.startedAt)
        try await store.create(.recorded(recording, title: "Appel", id: meeting), recording: recording)
        capture = MicrophoneCapture(source: source, timer: timer, store: store, meeting: meeting, clock: clock)
        log = StreamLog(capture.states)
        Scratch.beforeCleanup { [capture] in await capture.stop() }
    }

    private func settle() async {
        await capture.start()
    }

    private func expectWake(at seconds: Double, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("one wake at \(seconds), not \(timer.deadlines)", sourceLocation: sourceLocation) {
            let deadlines = timer.deadlines
            return deadlines.count == 1 && abs(deadlines[0] - seconds) < 0.002
        }
    }

    private func expectStart(_ count: Int, at seconds: Double, sourceLocation: SourceLocation = #_sourceLocation)
        async
    {
        await expectWake(at: seconds, sourceLocation: sourceLocation)
        timer.advance(to: seconds)
        await eventually("start \(count) at \(seconds), not \(source.starts)", sourceLocation: sourceLocation) {
            source.starts.count == count
        }
    }

    private func expectState(_ state: MicrophoneState, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("\(state), not \(log.all)", sourceLocation: sourceLocation) {
            log.last.map(rounded) == state
        }
    }

    private func running(sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("the microphone runs", sourceLocation: sourceLocation) { source.isRunning }
    }

    private func recording() async throws -> Recording {
        try await store.recording(for: meeting)
    }

    private func gaps() async throws -> [Span] {
        try await recording().gaps.map(Span.init)
    }

    private func samples(of file: String) throws -> [Int16] {
        try SegmentFile.samples(of: store.url(of: file, for: meeting))
    }

    private func sampleRate(of file: String) throws -> Double {
        try AVAudioFile(forReading: store.url(of: file, for: meeting)).fileFormat.sampleRate
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.folder(for: meeting).path).sorted()
    }

    @Test func aSimpleChangeClosesTheSegmentLeavesAShortGapAndOpensANewOne() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 2.0)
        await expectState(.recording)

        timer.advance(to: 2.0)
        source.changeConfiguration(toRate: 24_000)
        await expectState(.interrupted(since: 2.0))
        await expectStart(2, at: 3.0)
        await running()
        source.speak(from: 3.05, to: 4.0)
        await settle()
        timer.advance(to: 4.0)
        await capture.stop()

        let recording = try await recording()
        #expect(recording.segments.map(\.file) == ["microphone-1.caf", "microphone-2.caf"])
        #expect(recording.segments.map { rounded($0.start) } == [0.1, 3.05])
        #expect(try await gaps() == [Span(.unavailable, 2.0, 3.05)])
        #expect(try samples(of: "microphone-1.caf").count == 91_200)
        #expect(try samples(of: "microphone-2.caf").count == 22_800)
        #expect(try sampleRate(of: "microphone-2.caf") == 24_000)
        #expect(source.starts == [0, 3.0])
        await expectState(.stopped)
        #expect(log.all.map(rounded) == [.starting, .recording, .interrupted(since: 2.0), .recording, .stopped])
    }

    @Test func buffersThatJumpAheadAfterASleepCloseTheSegmentAndLeaveAGap() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0, level: 0.25)
        await expectState(.recording)

        source.speak(from: 5.0, to: 6.0, level: 0.5)
        await settle()
        timer.advance(to: 6.0)
        await capture.stop()

        let recording = try await recording()
        #expect(recording.segments.map(\.file) == ["microphone-1.caf", "microphone-2.caf"])
        #expect(recording.segments.map { rounded($0.start) } == [0.1, 5.0])
        #expect(try await gaps() == [Span(.unavailable, 1.0, 5.0)])
        #expect(try samples(of: "microphone-1.caf") == [Int16](repeating: 8_192, count: 43_200))
        #expect(try samples(of: "microphone-2.caf") == [Int16](repeating: 16_384, count: 48_000))
        #expect(source.starts == [0])
        await expectState(.stopped)
        #expect(log.all.map(rounded) == [.starting, .recording, .stopped])
    }

    @Test func theBurstOfT6WaitsForCalmAndThenBacksOffInsteadOfLooping() async throws {
        await capture.start()
        await running()
        source.speak(from: 0, to: 1.0)
        await expectState(.recording)

        for (time, rate) in [(1.0, 16_000.0), (1.6, 44_100), (2.5, 44_100), (3.3, 44_100), (4.2, 44_100)] {
            timer.advance(to: time)
            source.changeConfiguration(toRate: rate)
            await expectWake(at: time + 1)
        }
        await expectStart(2, at: 5.2)
        await running()
        source.speak(from: 5.25, to: 5.6)
        await settle()
        timer.advance(to: 5.6)
        source.changeConfiguration(toRate: 44_100)
        await expectStart(3, at: 6.6)
        await running()
        source.speak(from: 6.65, to: 6.8)
        await settle()
        timer.advance(to: 6.8)
        source.changeConfiguration(toRate: 44_100)
        await expectStart(4, at: 7.8)
        await running()
        source.speak(from: 7.85, to: 10.7)
        await settle()

        source.otherwise(.fail)
        timer.advance(to: 10.7)
        source.changeConfiguration()
        let retries = [(11.7, 12.7), (12.7, 14.7), (14.7, 18.7), (18.7, 26.7), (26.7, 36.7), (36.7, 46.7)]
        for (index, (attempt, retry)) in retries.enumerated() {
            await expectStart(5 + index, at: attempt)
            await expectWake(at: retry)
            timer.advance(to: attempt + 0.1)
            source.changeConfiguration()
            await settle()
            #expect(timer.deadlines.map(rounded) == [retry])
        }
        timer.advance(to: 40.7)
        await expectState(.lost(since: 10.7))
        #expect(try await gaps().last == Span(.unavailable, 10.7, nil))
        await capture.stop()

        let recording = try await recording()
        #expect(recording.segments.map(\.file) == (1...4).map { "microphone-\($0).caf" })
        #expect(recording.segments.map { rounded($0.start) } == [0, 5.25, 6.65, 7.85])
        #expect(
            try await gaps() == [
                Span(.unavailable, 1.0, 5.25), Span(.unavailable, 5.6, 6.65), Span(.unavailable, 6.8, 7.85),
                Span(.unavailable, 10.7, 40.7),
            ])
        #expect(try samples(of: "microphone-1.caf").count == 48_000)
        #expect(try samples(of: "microphone-2.caf").count == 15_435)
        #expect(try samples(of: "microphone-3.caf").count == 6_615)
        #expect(try samples(of: "microphone-4.caf").count == 125_685)
        #expect(try sampleRate(of: "microphone-4.caf") == 44_100)
        #expect(try files() == ["meeting.json"] + recording.segments.map(\.file) + ["recording.json"])

        let starts = source.starts.map(rounded)
        #expect(starts == [0, 5.2, 6.6, 7.8, 11.7, 12.7, 14.7, 18.7, 26.7, 36.7])
        #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 > 0.999 })
        #expect(starts.filter { $0 > 10.7 }.count == 6)
        #expect(source.mostStartsInFlight == 1)
        await expectState(.stopped)
        #expect(log.all.map(rounded).contains(.lost(since: 10.7)))
    }

    @Test func aMicrophoneThatNeverStartsIsLostSinceTheClick() async throws {
        source.otherwise(.fail)
        await capture.start()
        await expectStart(2, at: 1)
        await expectStart(3, at: 3)
        await expectState(.lost(since: 0))
        await expectWake(at: 7)

        #expect(try await gaps() == [Span(.unavailable, 0, nil)])
        #expect(log.all.map(rounded) == [.starting, .interrupted(since: 0), .lost(since: 0)])
        await capture.stop()
    }

    @Test func mutingClosesTheSegmentAndUnmutingOpensTheNextWithoutARestart() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0, level: 0.25)
        await expectState(.recording)

        timer.advance(to: 1.0)
        await capture.mute()
        source.speak(from: 1.0, to: 2.0, level: 0.75)
        timer.advance(to: 2.0)
        await capture.unmute()
        source.speak(from: 2.0, to: 3.0, level: 0.5)
        await settle()
        timer.advance(to: 3.0)
        await capture.stop()

        let recording = try await recording()
        #expect(recording.segments.map { rounded($0.start) } == [0.1, 2.0])
        #expect(try await gaps() == [Span(.muted, 1.0, 2.0)])
        #expect(try samples(of: "microphone-1.caf") == [Int16](repeating: 8_192, count: 43_200))
        #expect(try samples(of: "microphone-2.caf") == [Int16](repeating: 16_384, count: 48_000))
        #expect(source.starts == [0])
        await expectState(.stopped)
        #expect(log.all.map(rounded) == [.starting, .recording, .muted(since: 1.0), .recording, .stopped])
    }

    @Test func aChangeWhileMutedRestartsQuietlyAndUnmutingRecordsAgain() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0)
        await expectState(.recording)
        timer.advance(to: 1.0)
        await capture.mute()

        timer.advance(to: 1.5)
        source.changeConfiguration()
        await expectStart(2, at: 2.5)
        await running()
        source.speak(from: 2.55, to: 3.0)
        timer.advance(to: 3.0)
        await capture.unmute()
        source.speak(from: 3.0, to: 4.0)
        await settle()
        await capture.stop()

        #expect(try await recording().segments.map { rounded($0.start) } == [0.1, 3.0])
        #expect(try await gaps() == [Span(.muted, 1.0, 3.0)])
        await expectState(.stopped)
        #expect(log.all.map(rounded) == [.starting, .recording, .muted(since: 1.0), .recording, .stopped])
    }

    @Test func unmutingWhileTheMicrophoneIsDownTurnsTheGapIntoUnavailable() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0)
        await expectState(.recording)
        timer.advance(to: 1.0)
        await capture.mute()
        source.otherwise(.fail)
        source.changeConfiguration()
        await expectStart(2, at: 2.0)
        await expectWake(at: 3.0)

        timer.advance(to: 2.5)
        await capture.unmute()
        await expectState(.interrupted(since: 2.5))
        #expect(try await gaps() == [Span(.muted, 1.0, 2.5), Span(.unavailable, 2.5, nil)])
        await capture.stop()
    }

    @Test func mutingCutsTheVoiceAtTheClickNotAtTheNextBuffer() async throws {
        await capture.start()
        await running()
        source.speak(from: 0, to: 0.95)
        await expectState(.recording)

        timer.advance(to: 1.0)
        await capture.mute()
        source.speak(from: 0.95, to: 1.95, level: 0.75)
        timer.advance(to: 2.0)
        await capture.unmute()
        source.speak(from: 1.95, to: 3.0, level: 0.5)
        await settle()
        timer.advance(to: 3.0)
        await capture.stop()

        #expect(try await recording().segments.map { rounded($0.start) } == [0, 2.0])
        #expect(try await gaps() == [Span(.muted, 1.0, 2.0)])
        let spoken = [Int16](repeating: 8_192, count: 45_600) + [Int16](repeating: 24_575, count: 2_400)
        #expect(try samples(of: "microphone-1.caf") == spoken)
        #expect(try samples(of: "microphone-2.caf") == [Int16](repeating: 16_384, count: 48_000))
    }

    @Test func stoppingCutsTheVoiceAtTheClickEvenWhenItArrivesLater() async throws {
        await capture.start()
        await running()
        timer.advance(to: 1.0)
        source.speak(from: 0.1, to: 0.95)
        source.speakWhileStopping(from: 0.95, to: 1.25)
        await settle()

        await capture.stop()

        #expect(try samples(of: "microphone-1.caf") == [Int16](repeating: 8_192, count: 43_200))
        #expect(try await gaps().isEmpty)
    }

    @Test func mutingBeforeTheStartRecordsNothingUntilUnmuted() async throws {
        await capture.mute()
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0)
        await expectState(.muted(since: 0))

        timer.advance(to: 1.0)
        await capture.unmute()
        source.speak(from: 1.0, to: 1.5)
        await settle()
        await capture.stop()

        #expect(try await recording().segments.map { rounded($0.start) } == [1.0])
        #expect(try await gaps() == [Span(.muted, 0, 1.0)])
        #expect(try samples(of: "microphone-1.caf").count == 24_000)
    }

    @Test func anEngineThatFallsSilentIsRestarted() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0)
        await expectState(.recording)

        await settle()
        await expectWake(at: 3.2)
        timer.advance(to: 3.2)
        await expectWake(at: 4.0)
        #expect(log.last == .recording)
        timer.advance(to: 4.0)
        await expectState(.interrupted(since: 1.0))
        await expectStart(2, at: 5.0)
        #expect(source.stops == 1)
        await capture.stop()

        #expect(try await gaps() == [Span(.unavailable, 1.0, 5.0)])
    }

    @Test func aDriveThatRefusesTheTrackBacksOffUntilTheMicrophoneIsLost() async throws {
        await capture.start()
        await running()
        let folder = store.folder(for: meeting).path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        source.speak(from: 0.1, to: 0.2)
        await expectStart(2, at: 1.0)
        await running()
        source.speak(from: 1.05, to: 1.15)
        await expectStart(3, at: 3.0)
        await running()
        source.speak(from: 3.05, to: 3.15)

        await expectState(.lost(since: 0))
        await expectWake(at: 7.0)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        await capture.stop()
    }

    @Test func stoppingWhileWaitingForCalmNeverRestarts() async throws {
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0)
        await expectState(.recording)
        timer.advance(to: 1.0)
        source.changeConfiguration()
        await expectWake(at: 2.0)

        timer.advance(to: 1.5)
        await capture.stop()
        #expect(timer.deadlines.isEmpty)
        timer.advance(to: 30)
        await eventually("the source shuts down") { source.shutDowns == 1 }

        #expect(source.starts == [0])
        #expect(try await recording().segments.map(\.file) == ["microphone-1.caf"])
        #expect(try await gaps() == [Span(.unavailable, 1.0, 1.5)])
        await expectState(.stopped)
    }

    @Test func stoppingDuringABackOffNeverRestarts() async throws {
        source.then(.succeed, .fail)
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 1.0)
        await expectState(.recording)
        timer.advance(to: 1.0)
        source.changeConfiguration()
        await expectStart(2, at: 2.0)
        await expectWake(at: 3.0)

        timer.advance(to: 2.5)
        await capture.stop()
        timer.advance(to: 30)
        await eventually("the source shuts down") { source.shutDowns == 1 }

        #expect(source.starts == [0, 2.0])
        #expect(try await gaps() == [Span(.unavailable, 1.0, 2.5)])
    }

    @Test func anOpenThatHangsIsLostAndTheNextWaitsForItToReturn() async throws {
        source.then(.hang)
        await capture.start()
        await eventually("the start hangs") { source.isHanging }
        await expectWake(at: 5)

        timer.advance(to: 5)
        await expectState(.interrupted(since: 0))
        await expectWake(at: 6)
        timer.advance(to: 6)
        await expectWake(at: 8)
        timer.advance(to: 8)
        await expectState(.lost(since: 0))
        await expectWake(at: 12)
        #expect(source.starts == [0])

        timer.advance(to: 9)
        source.release()
        await eventually("the late engine stops") { source.stops == 1 }
        await expectStart(2, at: 12)
        await running()
        source.speak(from: 12.05, to: 13)
        await expectState(.recording)
        timer.advance(to: 13)
        await capture.stop()

        #expect(source.starts == [0, 12])
        #expect(source.mostStartsInFlight == 1)
        #expect(try await gaps() == [Span(.unavailable, 0, 12.05)])
        #expect(try samples(of: "microphone-1.caf").count == 45_600)
        await expectState(.stopped)
        #expect(log.all.map(rounded) == [.starting, .interrupted(since: 0), .lost(since: 0), .recording, .stopped])
    }

    @Test func stoppingWhileAnOpenHangsReturnsAndStopsTheLateEngine() async throws {
        source.then(.hang)
        await capture.start()
        await eventually("the start hangs") { source.isHanging }

        timer.advance(to: 0.5)
        await capture.stop()
        await expectState(.stopped)
        await eventually("the states end") { log.isFinished }
        #expect(source.shutDowns == 0)

        source.release()
        await eventually("the late engine stops") { source.shutDowns == 1 }
        #expect(!source.isRunning)
        #expect(try await recording().segments.isEmpty)
        #expect(try await gaps().isEmpty)
    }

    @Test func aChangeDuringAnOpenWaitsForCalmAgain() async throws {
        source.then(.hang)
        await capture.start()
        await eventually("the start hangs") { source.isHanging }

        timer.advance(to: 0.5)
        source.changeConfiguration()
        await settle()
        source.release()
        await eventually("the late engine stops") { source.stops == 1 }
        await expectStart(2, at: 1.5)
        await running()
        source.speak(from: 1.55, to: 2.0)
        await expectState(.recording)
        await capture.stop()

        #expect(try await gaps() == [Span(.unavailable, 0, 1.55)])
    }

    @Test func theTrackLevelsRiseWithTheVoice() async throws {
        var levels = capture.levels.makeAsyncIterator()
        await capture.start()
        await running()
        source.speak(from: 0.1, to: 0.3, level: 0.5)

        let level = await levels.next()
        #expect(abs((level ?? 0) - 0.5) < 0.001)
        await capture.stop()
    }
}

private func rounded(_ state: MicrophoneState) -> MicrophoneState {
    switch state {
    case .interrupted(let since): .interrupted(since: rounded(since))
    case .lost(let since): .lost(since: rounded(since))
    case .muted(let since): .muted(since: rounded(since))
    case .starting, .recording, .stopped: state
    }
}
