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
        _ meeting: UUID, firstTapBuffer: Int = 0,
        change: FakeChange? = nil, firstBuffers: [FakeBuffer] = [], buffers: [FakeBuffer] = [],
        lastBuffers: [FakeBuffer] = [], openError: FakeError? = nil, startError: FakeError? = nil,
        stopTakes: Duration = .zero, holding: Bool = false
    ) -> SystemAudioCapture {
        SystemAudioCapture(
            store: store, meeting: meeting, clock: time.clock,
            source: FakeTap(
                time: time, log: log, format: SystemAudioFormat(sampleRate: 1_000, firstTapBuffer: firstTapBuffer),
                change: change, firstBuffers: firstBuffers, buffers: buffers, lastBuffers: lastBuffers,
                openError: openError, startError: startError, stopTakes: stopTakes), holding: holding)
    }

    private func written(_ level: Float) -> Float {
        Float(Double(SegmentWriter.sample(level)) / Double(Int16.max))
    }

    private func samples(of file: String, in meeting: UUID) throws -> [Int16] {
        try SegmentFile.samples(of: store.url(of: file, for: meeting))
    }

    private func reports(
        of capture: SystemAudioCapture, until isLast: ([SystemAudioCapture.Report]) -> Bool
    ) async -> [SystemAudioCapture.Report] {
        let deadline = Task {
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            try? await capture.stop()
        }
        defer { deadline.cancel() }
        var all: [SystemAudioCapture.Report] = []
        for await report in capture.reports {
            all.append(report)
            if isLast(all) { break }
        }
        return all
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

    @Test func capturedAudioReachesTheDiskWithoutWaitingForTheStop() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 0, frames: 500)])

        try await capture.start()

        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 500 }
        #expect(SystemAudioCapture.drainInterval < .seconds(1))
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

    @Test func aStopAtAGivenTimeWritesNothingCapturedAfterIt() async throws {
        let id = try await meeting()
        let capture = capture(
            id, buffers: [.level(0.5, at: 0, frames: 100)], lastBuffers: [.level(0.25, at: 0.1, frames: 100)])

        try await capture.start()
        try await capture.stop(cuttingAt: 0.15)

        #expect(
            try samples(of: "system-1.caf", in: id)
                == [Int16](repeating: 16_384, count: 100) + [Int16](repeating: 8_192, count: 50))
    }

    @Test func aStopNeverTakesBackASoundAlreadyWritten() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 0, frames: 100), .level(0.25, at: 0.05, frames: 100)])

        try await capture.start()
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 200 }
        try await capture.stop(cuttingAt: 0.15)

        #expect(try samples(of: "system-1.caf", in: id).count == 200)
    }

    @Test func aStopTakesBackTheSilenceWrittenAfterIt() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0.5, at: 0, frames: 100), .level(0, at: 0.1, frames: 400)])

        try await capture.start()
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 500 }
        try await capture.stop(cuttingAt: 0.2)

        #expect(
            try samples(of: "system-1.caf", in: id)
                == [Int16](repeating: 16_384, count: 100) + [Int16](repeating: 0, count: 100))
    }

    @Test func theSilenceIsReportedFromItsFirstZeroUntilTheNextSound() async throws {
        let id = try await meeting()
        let soundIsBack = Flag(false)
        let capture = capture(
            id,
            buffers: [
                .level(0.5, at: 0, frames: 100), .level(0, at: 0.1, frames: 100), .level(0, at: 0.2, frames: 100),
                .level(0.5, at: 0.3, frames: 100, once: soundIsBack),
            ])

        try await capture.start()
        let silence = await reports(of: capture) { $0.last?.silentSince != nil }
        #expect(silence.last?.silentSince.map(rounded) == 0.1)
        await eventually("the silence is written") { (try? samples(of: "system-1.caf", in: id).count) == 300 }
        #expect(await capture.hasOnlyHeardSilence(since: 0.15))
        #expect(await !capture.hasOnlyHeardSilence(since: 0.05))
        soundIsBack.set(true)
        let sound = await reports(of: capture) { $0.last?.silentSince == nil }
        #expect(sound.last?.hearing == .sound)
        #expect(await !capture.hasOnlyHeardSilence(since: 0.15))
        try await capture.stop()
    }

    @Test func aHeldCaptureWritesNothingThenWritesFromItsFirstSound() async throws {
        let id = try await meeting()
        let capture = capture(
            id, buffers: [.level(0, at: 1, frames: 100), .level(0.5, at: 1.1, frames: 100)], holding: true)

        try await capture.start()
        _ = await reports(of: capture) { $0.last?.hearing == .sound }
        #expect(await capture.heldSound.map(rounded) == 1.1)
        #expect(try await store.recording(for: id).segments.isEmpty)
        await capture.takeOver(after: 1.1)
        try await capture.stop()

        let recording = try await store.recording(for: id)
        #expect(recording.segments.map { rounded($0.start) } == [1.1])
        #expect(recording.gaps.isEmpty)
        #expect(try samples(of: "system-1.caf", in: id) == [Int16](repeating: 16_384, count: 100))
    }

    @Test func aHeldCaptureThatFailsOnlyLeavesAGapOnceItShouldRecord() async throws {
        let id = try await meeting()
        let change = FakeChange(format: SystemAudioFormat(sampleRate: 500))
        change.happens.set(true)
        let capture = capture(id, change: change, holding: true)

        try await capture.start()
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }
        #expect(try await store.recording(for: id).gaps.isEmpty)
        #expect(await capture.heldSound == nil)
        await capture.takeOver(after: 2)

        let gaps = try await store.recording(for: id).gaps
        #expect(gaps.map(\.reason) == [.unavailable])
        #expect(gaps.map(\.start) == [2])
        #expect(gaps.allSatisfy { $0.isOpen })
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
        let change = FakeChange(format: SystemAudioFormat(sampleRate: 500))
        let halfRate = (0..<10).map { index in
            FakeBuffer.level(0.25, at: 0.1 + Double(index) / 10, frames: 50, once: change.isNoticed)
        }
        let capture = capture(
            id, change: change, buffers: [.level(0.25, at: 0, frames: 100)] + halfRate)

        try await capture.start()
        await eventually("the call is written") { (try? samples(of: "system-1.caf", in: id).count) == 100 }
        change.happens.set(true)
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }

        let recording = try await store.recording(for: id)
        #expect(recording.segments.map(\.file) == ["system-1.caf"])
        #expect(try samples(of: "system-1.caf", in: id).count == 100)
        #expect(recording.gaps.map(\.reason) == [.unavailable])
        #expect(abs((recording.gaps.first?.start ?? 0) - 0.1) < 0.000_1)
    }

    @Test func aSegmentThatCannotBeCreatedAfterAJumpLeavesGapsThatFollowEachOther() async throws {
        let id = try await meeting()
        try Data("someone else's file".utf8).write(to: store.url(of: "system-2.caf", for: id))
        let capture = capture(id, buffers: [.level(0.5, at: 1, frames: 100), .level(0.5, at: 4, frames: 100)])

        try await capture.start()
        for await _ in capture.reports {}
        await #expect(throws: (any Error).self) { try await capture.stop() }

        let gaps = try await store.recording(for: id).gaps
        #expect(gaps.map(\.reason) == [.unavailable, .unavailable])
        #expect(gaps.map { rounded($0.start) } == [1.1, 4])
        #expect(gaps.map { $0.end.map(rounded) } == [4, nil])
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

    @Test func aHoleInTheBuffersStartsANewSegmentAtTheTimeOfTheNextOneAfterAGap() async throws {
        let id = try await meeting()
        let capture = capture(
            id,
            buffers: [
                .level(0.5, at: 1, frames: 100), .level(0.5, at: 1.15, frames: 100), .level(0.5, at: 4, frames: 100),
            ])

        try await capture.start()
        try await capture.stop()

        let recording = try await store.recording(for: id)
        let segments = recording.segments
        #expect(recording.gaps.map(\.reason) == [.unavailable])
        #expect(recording.gaps.map { rounded($0.start) } == [1.2])
        #expect(recording.gaps.map { $0.end.map(rounded) } == [4])
        #expect(segments.map(\.file) == ["system-1.caf", "system-2.caf"])
        #expect(abs((segments.last?.start ?? 0) - 4) < 0.000_1)
        #expect(try samples(of: "system-1.caf", in: id).count == 200)
        #expect(try samples(of: "system-2.caf", in: id).count == 100)
        #expect(await capture.counters.segments == 2)
    }

    @Test func withoutAnyBufferNothingIsHeard() async throws {
        let id = try await meeting()
        let capture = capture(id)

        try await capture.start()
        let reports = await reports(of: capture) { _ in true }
        try await capture.stop()

        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { $0.hearing == .noBuffer })
        #expect(try await store.recording(for: id).segments.isEmpty)
    }

    @Test func onlyZerosAreSilence() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0, at: 0, frames: 500)])

        try await capture.start()
        let reports = await reports(of: capture) { $0.last?.hearing == .onlySilence }
        try await capture.stop()

        #expect(reports.last?.hearing == .onlySilence)
        #expect(try samples(of: "system-1.caf", in: id) == [Int16](repeating: 0, count: 500))
        #expect(await capture.counters.silentBuffers == 1)
    }

    @Test func theSmallestSoundIsHeard() async throws {
        let id = try await meeting()
        let capture = capture(id, buffers: [.level(0, at: 0, frames: 100), .level(0.001, at: 0.1, frames: 1)])

        try await capture.start()
        let reports = await reports(of: capture) { $0.last?.hearing == .sound }
        try await capture.stop()

        #expect(reports.last?.hearing == .sound)
    }

    @Test func theLevelIsTheRootMeanSquareOfTheLastFiftyMilliseconds() async throws {
        let id = try await meeting()
        let capture = capture(
            id,
            firstBuffers: [
                .level(0.5, at: 0, frames: 50), .level(0.25, at: 0.05, frames: 50), .level(1, at: 0.1, frames: 20),
            ])

        try await capture.start()
        let reports = await reports(of: capture) { $0.last?.level != nil }
        try await capture.stop()

        #expect(reports.last?.level == written(0.25))
    }

    @Test func aBurstOfAudioIsReportedOnceRatherThanOncePerWindow() async throws {
        let id = try await meeting()
        let burst = (0..<40).map { FakeBuffer.level(Float($0 + 1) / 64, at: Double($0) * 0.05, frames: 50) }
        let capture = capture(id, firstBuffers: burst)

        try await capture.start()
        let reports = await reports(of: capture) { $0.last?.level == written(40 / 64) }
        try await capture.stop()

        #expect(reports.count <= 2)
        #expect(reports.last?.level == written(40 / 64))
    }

    @Test func reportsComeAtMostTwentyTimesASecond() async throws {
        let id = try await meeting()
        let windows = (0..<3_000).map { (index: Int) -> FakeBuffer in
            .level(Float(index % 64 + 1) / 64, at: Double(index) / 20, frames: 50, after: .milliseconds(index * 10))
        }
        let capture = capture(id, buffers: windows)

        let started = ContinuousClock.now
        try await capture.start()
        let reports = await reports(of: capture) { $0.count == 21 }
        let elapsed = started.duration(to: .now)
        try await capture.stop()

        #expect(reports.count == 21)
        #expect(elapsed >= .seconds(1))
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
