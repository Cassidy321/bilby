import BilbyCore
import BilbyStorage
import BilbyTestSupport
import CoreAudio
import Foundation
import IOKit.audio
import Testing

@testable import BilbyAudio

@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
struct SystemAudioCaptureTests {
    private let store = MeetingStore(root: Scratch.folder.appending(path: "Meetings"))
    private let time = TestTime()
    private let log = TapLog()

    private func meeting() async throws -> UUID {
        let recording = Recording(startedAt: time.clock.startedAt)
        let meeting = Meeting.recorded(recording, title: "Appel")
        try await store.create(meeting, recording: recording)
        return meeting.id
    }

    private func capture(
        _ meeting: UUID, grace: Duration = SystemAudioCapture.silenceGrace, firstTapBuffer: Int = 0,
        change: (after: Duration, format: SystemAudioFormat)? = nil, buffers: [FakeBuffer] = [],
        lastBuffers: [FakeBuffer] = [], openError: FakeError? = nil, startError: FakeError? = nil,
        stopTakes: Duration = .zero
    ) -> SystemAudioCapture {
        SystemAudioCapture(
            store: store, meeting: meeting, clock: time.clock,
            source: FakeTap(
                time: time, log: log, format: SystemAudioFormat(sampleRate: 1_000, firstTapBuffer: firstTapBuffer),
                change: change, buffers: buffers, lastBuffers: lastBuffers, openError: openError,
                startError: startError, stopTakes: stopTakes),
            silenceGrace: grace)
    }

    private func written(_ level: Float) -> Float {
        Float(Double(SegmentWriter.sample(level)) / Double(Int16.max))
    }

    private func samples(of file: String, in meeting: UUID) throws -> [Int16] {
        try SegmentFile.samples(of: store.url(of: file, for: meeting))
    }

    private func firstReport(
        of capture: SystemAudioCapture, where matches: (SystemAudioCapture.Report) -> Bool
    ) async -> SystemAudioCapture.Report? {
        let deadline = Task {
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            try? await capture.stop()
        }
        defer { deadline.cancel() }
        for await report in capture.reports where matches(report) {
            return report
        }
        return nil
    }

    private func reports(
        of capture: SystemAudioCapture, for duration: Duration
    ) async throws -> [(at: ContinuousClock.Instant, report: SystemAudioCapture.Report)] {
        let collecting = Task {
            var all: [(at: ContinuousClock.Instant, report: SystemAudioCapture.Report)] = []
            for await report in capture.reports { all.append((.now, report)) }
            return all
        }
        try await Task.sleep(for: duration)
        try await capture.stop()
        return await collecting.value
    }

    @Test func theSegmentStartsAtTheHostTimeOfItsFirstBuffer() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 2.5, frames: 100), .level(0, at: 2.6, frames: 100)])

        try await capture.start()
        try await capture.stop()

        let segments = try await store.recording(for: id).segments
        #expect(segments.map(\.file) == ["system-1.caf"])
        #expect(abs((segments.first?.start ?? 0) - 2.5) < 0.000_1)
        #expect(
            try samples(of: "system-1.caf", in: id)
                == [Int16](repeating: 16_384, count: 100) + [Int16](repeating: 0, count: 100))
    }

    @Test func theSegmentIsListedBeforeItsFileIsCreated() async throws {
        let id = try await meeting()
        let blocking = store.url(of: "system-1.caf", for: id)
        try Data("someone else's file".utf8).write(to: blocking)
        let capture = capture(id, buffers: [.level(0.5, at: 1, frames: 100)])

        try await capture.start()
        for await _ in capture.reports {}
        await #expect {
            try await capture.stop()
        } throws: { error in
            (error as? CocoaError)?.code == .fileWriteFileExists
        }

        let recording = try await store.recording(for: id)
        #expect(recording.segments.map(\.file) == ["system-1.caf"])
        #expect(recording.gaps.map(\.track) == [.system])
        #expect(recording.gaps.map(\.reason) == [.unavailable])
        #expect(recording.gaps.allSatisfy { $0.isOpen })
        #expect(try Data(contentsOf: blocking) == Data("someone else's file".utf8))
        #expect(log.all.last == "stop")
    }

    @Test func capturedAudioIsOnDiskWithinASecond() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 0, frames: 500)])
        let started = ContinuousClock.now

        try await capture.start()
        var written: [Int16] = []
        while written.count < 500, started.duration(to: .now) < .seconds(1) {
            try await Task.sleep(for: .milliseconds(20))
            written = (try? samples(of: "system-1.caf", in: id)) ?? []
        }

        #expect(written.count == 500)
        try await capture.stop()
    }

    @Test func whatTheTapDeliversWhileStoppingIsWritten() async throws {
        let id = try await meeting()
        let capture = capture(
            id, buffers: [.level(0.5, at: 0, frames: 100)], lastBuffers: [.level(0.25, at: 0.1, frames: 100)])

        try await capture.start()
        try await capture.stop()

        #expect(
            try samples(of: "system-1.caf", in: id)
                == [Int16](repeating: 16_384, count: 100) + [Int16](repeating: 8_192, count: 100))
    }

    @Test func theMicrophoneOfAHeadsetUsedAsTheOutputStaysOutOfTheCallTrack() async throws {
        let id = try await meeting()
        let capture = capture(
            id, firstTapBuffer: 1, buffers: [.headset(call: 0.25, microphone: 0.5, at: 0, frames: 100)])

        try await capture.start()
        try await capture.stop()

        let written = try samples(of: "system-1.caf", in: id)
        #expect(Set(written) == [8_192])
        #expect(written.count == 100)
    }

    @Test func anInputThatAppearsDuringTheCallEndsTheTrackInsteadOfMixingIn() async throws {
        let id = try await meeting()
        let capture = capture(
            id,
            buffers: [
                .level(0.25, at: 0, frames: 100), .headset(call: 0.25, microphone: 0.5, at: 0.1, frames: 100),
            ])

        try await capture.start()
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }

        let recording = try await store.recording(for: id)
        #expect(Set(try samples(of: "system-1.caf", in: id)) == [8_192])
        #expect(recording.gaps.map(\.reason) == [.unavailable])
        #expect(abs((recording.gaps.first?.start ?? 0) - 0.1) < 0.000_1)
    }

    @Test func aNewRateDuringTheCallEndsTheTrackInsteadOfStretchingIt() async throws {
        let id = try await meeting()
        let halfRate = (0..<10).map { index in
            FakeBuffer.level(0.25, at: 0.1 + Double(index) / 10, frames: 50, after: .milliseconds(300))
        }
        let capture = capture(
            id, change: (.milliseconds(200), SystemAudioFormat(sampleRate: 500)),
            buffers: [.level(0.25, at: 0, frames: 100)] + halfRate)

        try await capture.start()
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }

        let recording = try await store.recording(for: id)
        #expect(recording.segments.map(\.file) == ["system-1.caf"])
        #expect(try samples(of: "system-1.caf", in: id).count == 100)
        #expect(recording.gaps.map(\.reason) == [.unavailable])
        #expect(abs((recording.gaps.first?.start ?? 0) - 0.1) < 0.000_1)
    }

    @Test func aFailureOpensTheGapWhereTheWrittenAudioEnds() async throws {
        let id = try await meeting()
        try Data("someone else's file".utf8).write(to: store.url(of: "system-2.caf", for: id))
        let capture = capture(id, buffers: [.level(0.5, at: 1, frames: 100), .level(0.5, at: 4, frames: 100)])

        try await capture.start()
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }

        let gaps = try await store.recording(for: id).gaps
        #expect(gaps.map(\.reason) == [.unavailable])
        #expect(abs((gaps.first?.start ?? 0) - 1.1) < 0.000_1)
    }

    @Test func aTickDueWhileTheTapStopsDoesNotTurnTheStopIntoAFailure() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 0, frames: 100)], stopTakes: .milliseconds(80))

        try await capture.start()
        try await Task.sleep(for: .milliseconds(120))
        try await capture.stop()

        #expect(try await store.recording(for: id).gaps.isEmpty)
        #expect(try samples(of: "system-1.caf", in: id).count == 100)
    }

    @Test func stoppingAfterAFailureWaitsForItsGap() async throws {
        let id = try await meeting()
        try Data("someone else's file".utf8).write(to: store.url(of: "system-1.caf", for: id))
        let capture = capture(id, buffers: [.level(0.5, at: 1, frames: 100)])

        try await capture.start()
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }

        let onDisk = try Data(contentsOf: store.url(of: MeetingStore.recordingFile, for: id))
        #expect(try BilbyJSON.decoder().decode(Recording.self, from: onDisk).gaps.count == 1)
    }

    @Test func aHoleInTheBuffersStartsANewSegmentAtTheTimeOfTheNextOne() async throws {
        let id = try await meeting()
        let capture = capture(
            id,
            buffers: [
                .level(0.5, at: 1, frames: 100), .level(0.5, at: 1.15, frames: 100), .level(0.5, at: 4, frames: 100),
            ])

        try await capture.start()
        try await capture.stop()

        let segments = try await store.recording(for: id).segments
        #expect(segments.map(\.file) == ["system-1.caf", "system-2.caf"])
        #expect(abs((segments.last?.start ?? 0) - 4) < 0.000_1)
        #expect(try samples(of: "system-1.caf", in: id).count == 200)
        #expect(try samples(of: "system-2.caf", in: id).count == 100)
        #expect(await capture.counters.segments == 2)
    }

    @Test func withoutAnyBufferNothingIsHeardAfterTheGrace() async throws {
        let id = try await meeting()
        let capture = capture(id, grace: .milliseconds(200))

        try await capture.start()
        let report = await firstReport(of: capture) { $0.heardNothingFromTheCall }
        try await capture.stop()

        #expect(report?.hearing == .noBuffer)
        #expect(try await store.recording(for: id).segments.isEmpty)
    }

    @Test func onlyZerosAreSilenceAndNothingIsHeardAfterTheGrace() async throws {
        let id = try await meeting()
        let capture = capture(id, grace: .milliseconds(200), buffers: [.level(0, at: 0, frames: 500)])

        try await capture.start()
        let report = await firstReport(of: capture) { $0.heardNothingFromTheCall }
        try await capture.stop()

        #expect(report?.hearing == .onlySilence)
        #expect(try samples(of: "system-1.caf", in: id) == [Int16](repeating: 0, count: 500))
        #expect(await capture.counters.silentBuffers == 1)
    }

    @Test func nothingIsSaidBeforeTheGraceIsOver() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0, at: 0, frames: 500)])

        try await capture.start()
        let reports = try await reports(of: capture, for: .milliseconds(200)).map { $0.report }

        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { !$0.heardNothingFromTheCall && $0.hearing == .onlySilence })
    }

    @Test func aSoundIsHeardAndNeverReportedAsNothing() async throws {
        let id = try await meeting()
        let capture = capture(
            id, grace: .milliseconds(200),
            buffers: [.level(0, at: 0, frames: 100), .level(0.001, at: 0.1, frames: 1)])

        try await capture.start()
        let reports = try await reports(of: capture, for: .milliseconds(600)).map { $0.report }

        #expect(reports.last?.hearing == .sound)
        #expect(reports.allSatisfy { !$0.heardNothingFromTheCall })
    }

    @Test func aSoundAfterTheGraceTakesBackNothingHeard() async throws {
        let id = try await meeting()
        let capture = capture(
            id, grace: .milliseconds(200),
            buffers: [.level(0, at: 0, frames: 100), .level(0.5, at: 1, frames: 100, after: .milliseconds(600))])

        try await capture.start()
        let nothing = await firstReport(of: capture) { $0.heardNothingFromTheCall }
        let heard = await firstReport(of: capture) { $0.hearing == .sound }
        try await capture.stop()

        #expect(nothing?.hearing == .onlySilence)
        #expect(heard?.heardNothingFromTheCall == false)
    }

    @Test func theLevelIsTheRootMeanSquareOfTheLastFiftyMilliseconds() async throws {
        let id = try await meeting()
        let capture = capture(
            id,
            buffers: [
                .level(0.5, at: 0, frames: 50), .level(0.25, at: 0.05, frames: 50), .level(1, at: 0.1, frames: 20),
            ])

        try await capture.start()
        let report = await firstReport(of: capture) { $0.level != nil }
        try await capture.stop()

        #expect(report?.level == written(0.25))
    }

    @Test func aBurstOfAudioIsReportedOnceRatherThanOncePerWindow() async throws {
        let id = try await meeting()
        let burst = (0..<40).map { FakeBuffer.level(Float($0 + 1) / 64, at: Double($0) * 0.05, frames: 50) }
        let capture = capture(id, buffers: burst)

        try await capture.start()
        let reports = try await reports(of: capture, for: .milliseconds(200)).map { $0.report }

        #expect(reports.count <= 2)
        #expect(reports.last?.level == written(40 / 64))
    }

    @Test func reportsComeAtMostTwentyTimesASecond() async throws {
        let id = try await meeting()
        let stream = (0..<150).map { (index: Int) -> FakeBuffer in
            let level: Float = index / 5 % 2 == 0 ? 0.5 : 0.25
            return .level(level, at: Double(index) / 100, frames: 10, after: .milliseconds(index * 10))
        }
        let capture = capture(id, buffers: stream)

        try await capture.start()
        let times = try await reports(of: capture, for: .milliseconds(1_600)).map { $0.at }

        let busiest = times.indices.map { first in
            times[first...].prefix { times[first].duration(to: $0) < .seconds(1) }.count
        }.max()
        #expect(times.count >= 10)
        #expect((busiest ?? 0) <= 20)
    }

    @Test func stoppingReleasesTheTapAndEndsTheReports() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 0, frames: 100)])

        try await capture.start()
        try await capture.stop()
        for await _ in capture.reports {}
        try await capture.stop()

        #expect(Array(log.all.prefix(3)) == ["open", "start", "stop"])
        #expect(Set(log.all.dropFirst(2)) == ["stop"])
        #expect(await capture.counters.buffers == 1)
        #expect(await capture.counters.framesWritten == 100)
    }

    @Test func twoStopsAtOnceBothWaitForTheLastBuffer() async throws {
        let id = try await meeting()
        let capture = capture(
            id, buffers: [.level(0.5, at: 0, frames: 100)], lastBuffers: [.level(0.5, at: 0.1, frames: 100)])

        try await capture.start()
        async let first: Void = capture.stop()
        async let second: Void = capture.stop()
        _ = try await (first, second)

        #expect(try samples(of: "system-1.caf", in: id).count == 200)
    }

    @Test func aTapThatCannotOpenIsReleased() async throws {
        let id = try await meeting()
        let capture = capture(id, openError: FakeError())

        await #expect(throws: FakeError()) { try await capture.start() }
        for await _ in capture.reports {}
        try await capture.stop()

        #expect(log.all == ["open", "stop"])
        #expect(try await store.recording(for: id).segments.isEmpty)
    }

    @Test func aTapThatCannotStartIsReleased() async throws {
        let id = try await meeting()
        let capture = capture(id, startError: FakeError())

        await #expect(throws: FakeError()) { try await capture.start() }
        try await capture.stop()

        #expect(Array(log.all.prefix(3)) == ["open", "start", "stop"])
    }

    @Test func startingTwiceIsRefused() async throws {
        let id = try await meeting()
        let capture = capture(id)

        try await capture.start()
        await #expect(throws: SystemAudioCapture.CaptureError.alreadyStarted) { try await capture.start() }
        try await capture.stop()

        #expect(log.all.filter { $0 == "start" }.count == 1)
    }

    @Test func stoppingBeforeStartingEndsTheReports() async throws {
        let capture = capture(try await meeting())

        try await capture.stop()
        for await _ in capture.reports {}

        await #expect(throws: SystemAudioCapture.CaptureError.alreadyStarted) { try await capture.start() }
        #expect(log.all == ["stop"])
    }
}

struct LevelMeterTests {
    @Test func aWindowIsFiftyMilliseconds() {
        #expect(SystemAudioCapture.LevelMeter(sampleRate: 48_000).windowFrames == 2_400)
        #expect(SystemAudioCapture.LevelMeter(sampleRate: 44_100).windowFrames == 2_205)
    }

    @Test func measuresWhatTheSegmentHolds() {
        var meter = SystemAudioCapture.LevelMeter(sampleRate: 40)
        let half = Double(SegmentWriter.sample(0.5)) / Double(Int16.max)
        [Float](repeating: 0.5, count: 2).withUnsafeBufferPointer { meter.add($0, channels: 1) }
        #expect(meter.latest == Float(half))

        [Float](repeating: 0.5, count: 2).withUnsafeBufferPointer { meter.add($0, channels: 2) }
        [0.5, -0.5].withUnsafeBufferPointer { meter.add($0, channels: 2) }
        #expect(meter.latest == Float((half * half / 2).squareRoot()))

        [3, .nan].withUnsafeBufferPointer { meter.add($0, channels: 1) }
        #expect(meter.latest == Float(0.5).squareRoot())
    }

    @Test func anUnfinishedWindowKeepsTheLastLevel() {
        var meter = SystemAudioCapture.LevelMeter(sampleRate: 1_000)
        [Float](repeating: 0.5, count: 49).withUnsafeBufferPointer { meter.add($0, channels: 1) }
        #expect(meter.latest == nil)

        [Float](repeating: 0.5, count: 1).withUnsafeBufferPointer { meter.add($0, channels: 1) }
        #expect(meter.latest == Float(Double(SegmentWriter.sample(0.5)) / Double(Int16.max)))
    }
}

struct ProcessTapLayoutTests {
    private let stereo = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32,
        mReserved: 0)

    @Test func theTapComesAfterTheInputsOfTheOutputDevice() {
        #expect(ProcessTap.firstTapBuffer(inputBuffers: 1, tap: stereo) == 0)
        #expect(ProcessTap.firstTapBuffer(inputBuffers: 2, tap: stereo) == 1)
        #expect(ProcessTap.firstTapBuffer(inputBuffers: 0, tap: stereo) == 0)
    }

    @Test func aPlanarTapTakesOneBufferPerChannel() {
        var planar = stereo
        planar.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        #expect(ProcessTap.firstTapBuffer(inputBuffers: 3, tap: planar) == 1)
        #expect(ProcessTap.firstTapBuffer(inputBuffers: 2, tap: planar) == 0)
    }
}

struct DefaultOutputTests {
    private let speakers = UInt32(kIOAudioOutputPortSubTypeInternalSpeaker)
    private let headphones = UInt32(kIOAudioOutputPortSubTypeHeadphones)

    @Test func onlyTheBuiltInSpeakersCallForHeadphones() {
        #expect(DefaultOutput.isBuiltInSpeakers(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: speakers))
        #expect(!DefaultOutput.isBuiltInSpeakers(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: headphones))
        #expect(!DefaultOutput.isBuiltInSpeakers(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: nil))
        #expect(!DefaultOutput.isBuiltInSpeakers(transport: kAudioDeviceTransportTypeBluetooth, dataSource: nil))
        #expect(!DefaultOutput.isBuiltInSpeakers(transport: kAudioDeviceTransportTypeUSB, dataSource: speakers))
    }
}
