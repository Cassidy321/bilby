import Accelerate
import BilbyAudio
import BilbyCore
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyStorage

@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct RecordingAssemblerTests {
    private static let finished = [
        "audio.m4a", "meeting.json", "microphone.m4a", "recording.json", "system.m4a",
    ]

    private func shortCall(stopped: Bool = true) async throws -> RecordedCall {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0.5, Sound.clicks(3.5, at: [1.5, 3]))
        try await call.record(.system, at: 1.25, Sound.clicks(4.75, at: [1.25, 4]))
        try await call.record(.microphone, at: 4.5, Sound.clicks(1.5, at: [1], rate: 24_000), rate: 24_000)
        if stopped { try await call.stop(at: 6) }
        return call
    }

    private func expectWholeShortCall(_ call: RecordedCall) async throws {
        #expect(try call.files() == Self.finished)
        #expect(abs(try await call.store.meeting(call.id).duration - 6) < 0.001)
        for (file, clicks) in [
            ("microphone.m4a", [2, 3.5, 5.5]), ("system.m4a", [2.5, 5.25]), ("audio.m4a", [2, 2.5, 3.5, 5.25, 5.5]),
        ] {
            let audio = try call.audio(file)
            #expect(abs(audio.samples.count - 6 * Playback.rate) < 100, "\(file)")
            for click in clicks { #expect(audio.hasClick(at: click), "\(file) at \(click) s") }
        }
    }

    @Test func theTracksShareOneTimeline() async throws {
        let call = try await shortCall()
        let recorded = try call.segments().values.reduce(0) { $0 + $1.count }

        let meeting = try await RecordingAssembler(store: call.store).assemble(call.id)

        try await expectWholeShortCall(call)
        #expect(meeting == (try await call.store.meeting(call.id)))
        #expect(meeting.origin.fileSize == Int64(recorded))
        #expect(meeting.transcription.state == .none)
        let lengths = try ["microphone.m4a", "system.m4a", "audio.m4a"].map { try call.audio($0).samples.count }
        #expect(Set(lengths).count == 1)
    }

    @Test func aGapBecomesSilence() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 1, Sound.tone(2))
        try await call.record(.microphone, at: 6, Sound.tone(2))
        try await call.stop(at: 8)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        let voice = try call.audio("microphone.m4a")
        for silence in [0..<0.9, 3.1..<5.9] { #expect(voice.level(silence) < -90) }
        for tone in [1.1..<2.9, 6.1..<7.9] { #expect(abs(voice.level(tone) + 20) < 0.5) }
    }

    @Test func segmentsAtDifferentRatesFollowEachOther() async throws {
        let call = try await RecordedCall.start()
        let rates = [24_000, 48_000, 44_100, 16_000, 96_000]
        for (index, rate) in rates.enumerated() {
            let samples = Sound.mix(Sound.tone(2, at: -40, rate: rate), Sound.clicks(2, at: [1], rate: rate))
            try await call.record(.microphone, at: Double(2 * index), samples, rate: rate)
        }
        try await call.stop(at: 10)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        let voice = try call.audio("microphone.m4a")
        #expect(abs(voice.samples.count - 10 * Playback.rate) < 100)
        for index in rates.indices {
            let start = Double(2 * index)
            #expect(voice.hasClick(at: start + 1), "\(rates[index]) Hz")
            #expect(abs(voice.level(start + 0.1..<start + 0.8) + 40) < 1, "\(rates[index]) Hz")
        }
    }

    @Test func overlappingSegmentsKeepTheClock() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0, Sound.clicks(3, at: [2.95]))
        try await call.record(.microphone, at: 2.92, Sound.clicks(3, at: [0.03, 2], rate: 44_100), rate: 44_100)
        try await call.stop(at: 5.92)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        let voice = try call.audio("microphone.m4a")
        #expect(voice.hasClick(at: 2.95))
        #expect(voice.level(2.97..<3.2) < -60)
        #expect(voice.hasClick(at: 4.92))
    }

    @Test func aRecordingWithoutAStopReasonIsClosedAtItsLastSound() async throws {
        let call = try await shortCall(stopped: false)
        try await call.store.updateRecording(call.id) { try $0.openGap(.system, .unavailable, at: 5.9) }

        try await RecordingAssembler(store: call.store).assemble(call.id)

        let recording = try await call.store.recording(for: call.id)
        #expect(recording.stopReason == .interrupted)
        #expect(recording.gaps.compactMap(\.end).map { ($0 * 1_000).rounded() } == [6_000])
        try await expectWholeShortCall(call)
    }

    @Test func aListedSegmentWithoutAFileIsAGap() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0, Sound.tone(2))
        _ = try await call.store.updateRecording(call.id) { try $0.openSegment(.microphone, at: 2) }
        try await call.record(.microphone, at: 4, Sound.tone(2))
        try await call.record(.microphone, at: 6, [])
        try Data().write(to: try await call.record(.microphone, at: 7, []))

        let meeting = try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(abs(meeting.duration - 6) < 0.001)
        let voice = try call.audio("microphone.m4a")
        #expect(voice.level(2.1..<3.9) < -90)
        #expect(abs(voice.level(4.1..<5.9) + 20) < 0.5)
        #expect(try call.segments().isEmpty)
    }

    @Test(arguments: [true, false]) func aFileCutByACrashIsReadToItsLastSample(headerWasClosed: Bool) async throws {
        let call = try await RecordedCall.start()
        let file = try await call.record(.microphone, at: 0, Sound.clicks(3, at: [1, 2.9]), closing: headerWasClosed)
        let whole = try Data(contentsOf: file)
        try whole.dropLast(2 * 48 * 50 + 1).write(to: file)

        let meeting = try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(abs(meeting.duration - 2.95) < 0.001)
        let voice = try call.audio("microphone.m4a")
        for click in [1, 2.9] { #expect(voice.hasClick(at: click)) }
    }

    @Test func aCrashAfterEachStepStillGivesTheWholeRecording() async throws {
        let call = try await shortCall(stopped: false)
        let crashes = Scratch.folder.appending(path: "crashes")
        let copies = OSAllocatedUnfairLock(initialState: [(step: RecordingAssembler.Step?, call: RecordedCall)]())
        let crash: @Sendable (RecordingAssembler.Step?) throws -> Void = { step in
            try copies.withLock { copies in
                copies.append((step, try call.copy(to: crashes.appending(path: "\(copies.count)"))))
            }
        }

        try await RecordingAssembler(store: call.store, reached: crash).assemble(call.id) { done in
            if copies.withLock({ copies in copies.count { $0.step == nil } }) < 3, done < 0.95 { try? crash(nil) }
        }
        try await expectWholeShortCall(call)

        let crashed = copies.withLock { $0 }
        #expect(crashed.count { $0.step == nil } == 3)
        #expect(
            crashed.compactMap(\.step) == [
                .closed, .written, .moved, .moved, .moved, .saved, .erased, .erased, .erased,
            ])
        for crash in crashed {
            try await RecordingAssembler(store: crash.call.store).assemble(call.id)
            try await expectWholeShortCall(crash.call)
            #expect(try await crash.call.store.recording(for: call.id).stopReason == .interrupted)
        }
    }

    @Test func aCrashWhileErasingNeverRebuildsFromWhatIsLeft() async throws {
        let call = try await shortCall()
        let left = try Data(contentsOf: call.folder.appending(path: "system-1.caf"))
        let assembled = try await RecordingAssembler(store: call.store).assemble(call.id)
        let tracks = try Self.finished.map { try Data(contentsOf: call.folder.appending(path: $0)) }
        try left.write(to: call.folder.appending(path: "system-1.caf"))

        #expect(try await RecordingAssembler(store: call.store).assemble(call.id) == assembled)

        #expect(try call.files() == Self.finished)
        #expect(try Self.finished.map { try Data(contentsOf: call.folder.appending(path: $0)) } == tracks)
    }

    @Test func segmentsAreKeptWhileATrackIsMissing() async throws {
        let call = try await shortCall()
        let segments = try call.segments()
        try await call.store.update(call.id) { $0.duration = 6 }

        await #expect(throws: RecordingAssemblyError.tracksMissing) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.segments() == segments)
    }

    @Test(arguments: [RecordingAssembler.Step.closed, .written, .moved])
    func aFullDiskKeepsTheRecording(step: RecordingAssembler.Step) async throws {
        let call = try await shortCall()
        let segments = try call.segments()

        await #expect(throws: CocoaError.self) {
            try await RecordingAssembler(store: call.store) { reached in
                if reached == step { throw CocoaError(.fileWriteOutOfSpace) }
            }.assemble(call.id)
        }

        #expect(try call.segments() == segments)
        #expect(try call.files().allSatisfy { !$0.contains("partial") })
        #expect(try await call.store.meeting(call.id).duration == 0)
        try await RecordingAssembler(store: call.store).assemble(call.id)
        try await expectWholeShortCall(call)
    }

    @Test func aFolderThatCannotBeWrittenKeepsTheRecording() async throws {
        let call = try await shortCall()
        let segments = try call.segments()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: call.folder.path)

        await #expect(throws: (any Error).self) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: call.folder.path)
        #expect(try call.segments() == segments)
        try await RecordingAssembler(store: call.store).assemble(call.id)
        try await expectWholeShortCall(call)
    }

    @Test(arguments: [0.0, 0.3, 0.6, 0.9]) func cancellingKeepsTheRecording(after progress: Double) async throws {
        let call = try await shortCall()
        let segments = try call.segments()

        let task = Task {
            try await RecordingAssembler(store: call.store).assemble(call.id) { done in
                if done >= progress { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try call.segments() == segments)
        #expect(try call.files() == (segments.keys + ["meeting.json", "recording.json"]).sorted())
        #expect(try await call.store.meeting(call.id).duration == 0)
    }

    @Test func aRecordingWithoutACallHasNoSystemTrack() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0.5, Sound.clicks(3, at: [1]))
        try await call.stop(at: 3.5)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(try call.files() == ["audio.m4a", "meeting.json", "microphone.m4a", "recording.json"])
        for file in ["microphone.m4a", "audio.m4a"] { #expect(try call.audio(file).hasClick(at: 1.5)) }
    }

    @Test(arguments: [false, true]) func aCallNeverHeardIsOnlyKeptAfterACrashIfItsTrackIsSilent(
        soundAtTheEnd: Bool
    ) async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0.5, Sound.clicks(12, at: [1]))
        try await call.record(.system, at: 0.5, soundAtTheEnd ? Sound.clicks(12, at: [11.9]) : Sound.silence(12))
        try await call.store.updateRecording(call.id) { $0.heardNothingFromTheCall = true }

        try await RecordingAssembler(store: call.store).assemble(call.id)

        let recording = try await call.store.recording(for: call.id)
        #expect(recording.stopReason == .interrupted)
        #expect(recording.heardNothingFromTheCall == !soundAtTheEnd)
    }

    @Test func aCrashNeverMakesUpACallNeverHeard() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0.5, Sound.clicks(3, at: [1]))
        try await call.record(.system, at: 0.5, Sound.silence(3))

        try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(try await !call.store.recording(for: call.id).heardNothingFromTheCall)
    }

    @Test func aRecordingWithoutAMicrophoneStillHasTheCall() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.system, at: 0.5, Sound.clicks(3, at: [1]))
        try await call.stop(at: 3.5)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(try call.files() == ["audio.m4a", "meeting.json", "recording.json", "system.m4a"])
        for file in ["system.m4a", "audio.m4a"] { #expect(try call.audio(file).hasClick(at: 1.5)) }
    }

    @Test func aRecordingWithoutAnySoundIsLeftAsItIs() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0, [])
        _ = try await call.store.updateRecording(call.id) { try $0.openSegment(.system, at: 0) }
        let files = try call.files()

        await #expect(throws: AudioTranscoderError.noAudioTrack) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.files() == files)
    }

    @Test(arguments: [1, 47, 481]) func aRecordingOfAFewSamplesIsAssembled(frames: Int) async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 0, [Float](repeating: 0.1, count: frames))

        try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(try call.files() == ["audio.m4a", "meeting.json", "microphone.m4a", "recording.json"])
    }

    @Test func aSegmentThatCannotBeReadStopsTheAssembly() async throws {
        let call = try await shortCall()
        try Data(repeating: 7, count: 5_000).write(to: call.folder.appending(path: "microphone-2.caf"))
        let segments = try call.segments()

        await #expect(throws: (any Error).self) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.segments() == segments)
        #expect(try await call.store.meeting(call.id).duration == 0)
    }

    @Test func onlySegmentsAreEverErased() async throws {
        let call = try await shortCall()
        let url = call.folder.appending(path: MeetingStore.recordingFile)
        let renamed = try String(contentsOf: url, encoding: .utf8).replacing("system-1.caf", with: "audio.m4a")
        try Data(renamed.utf8).write(to: url)
        try FileManager.default.moveItem(
            at: call.folder.appending(path: "system-1.caf"), to: call.folder.appending(path: "audio.m4a"))
        let files = try call.files()

        await #expect(throws: AudioTranscoderError.self) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.files() == files)
    }

    @Test(arguments: [[UInt8](repeating: 0, count: 7) + [4], Array("dat`".utf8)])
    func soundHiddenByADamagedHeaderIsKept(damage: [UInt8]) async throws {
        let call = try await shortCall()
        let file = call.folder.appending(path: "microphone-1.caf")
        var damaged = try Data(contentsOf: file)
        let start = damage.count == 8 ? 56 : 52
        damaged.replaceSubrange(start..<start + damage.count, with: damage)
        try damaged.write(to: file)
        let segments = try call.segments()

        await #expect(throws: AudioTranscoderError.self) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.segments() == segments)
    }

    @Test func soundPlacedBeforeTheRecordingIsKept() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: -5, Sound.tone(3))
        try await call.record(.system, at: 0, Sound.tone(4))
        let segments = try call.segments()

        await #expect(throws: AudioTranscoderError.self) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.segments() == segments)
    }

    @Test func aMissingSegmentThatMakesNoSenseIsAGap() async throws {
        let call = try await shortCall()
        let url = call.folder.appending(path: MeetingStore.recordingFile)
        let json = try String(contentsOf: url, encoding: .utf8).replacing(
            "\"segments\" : [",
            with: #""segments" : [ { "track" : "system", "file" : "system-9.caf", "start" : 1e17 },"#)
        try Data(json.utf8).write(to: url)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        try await expectWholeShortCall(call)
    }

    @Test func aMeetingDeletedMeanwhileKeepsItsSegmentsAndNothingElse() async throws {
        let call = try await shortCall()
        let files = try call.files()
        let folder = call.folder
        let deleted = call.store.deletedFolder(for: call.id)

        await #expect(throws: (any Error).self) {
            try await RecordingAssembler(store: call.store) { step in
                guard step == .written else { return }
                try FileManager.default.createDirectory(
                    at: deleted.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: folder, to: deleted)
            }.assemble(call.id)
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: deleted.path).sorted() == files)
        _ = try await call.store.putBack(call.id)
        try await RecordingAssembler(store: call.store).assemble(call.id)
        try await expectWholeShortCall(call)
    }

    @Test func backgroundNoiseStaysFarBelowTheCall() async throws {
        let call = try await RecordedCall.start()
        let noise = vDSP.multiply(27, Sound.roomNoise(seconds: 30, rate: 48_000))
        try await call.record(.microphone, at: 0, noise)
        try await call.record(.system, at: 0, Sound.speech(seconds: 30, seed: 1, spoken: 0..<15, rate: 48_000))
        try await call.stop(at: 30)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        #expect(abs(try call.audio("microphone.m4a").level(18..<29) + 50) < 2)
        let audio = try call.audio("audio.m4a")
        #expect(audio.level(18..<29) < audio.level(0..<15) - 15)
    }

    @Test func theRateOfTheOutputDeviceDoesNotChangeTheLevel() async throws {
        for rate in [48_000, 192_000] {
            let call = try await RecordedCall.start(in: Scratch.folder.appending(path: "\(rate)"))
            let tone = Sound.mix(
                Sound.tone(6, at: -32, hertz: 1_000, rate: rate),
                Sound.silence(3, rate: rate) + Sound.tone(3, at: -80, hertz: 300, rate: rate))
            try await call.record(.system, at: 0, tone, rate: rate)
            let source = try await AudioWork().source(
                of: try await call.store.recording(for: call.id), in: call.folder)

            let levels = try await AudioWork().levels(of: try #require(source.tracks[.system]), count: 6 * 16_000)

            #expect(abs(10 * log10f(vDSP.mean(levels[100..<500])) + 32) < 0.2, "\(rate) Hz")
        }
    }

    @Test func aStartThatMakesNoSenseStopsTheAssembly() async throws {
        let call = try await RecordedCall.start()
        try await call.record(.microphone, at: 1e15, Sound.tone(1))

        await #expect(throws: AudioTranscoderError.self) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.segments().count == 1)
    }

    @Test func aRecordingIsAssembledOnlyOnceAtATime() async throws {
        let call = try await shortCall()
        let refused = OSAllocatedUnfairLock(initialState: false)
        let folder = call.folder

        try await RecordingAssembler(store: call.store) { step in
            guard step == .written else { return }
            let descriptor = try DurableFile.open(folder, flags: O_RDONLY | O_DIRECTORY)
            defer { close(descriptor) }
            refused.withLock { $0 = flock(descriptor, LOCK_EX | LOCK_NB) != 0 }
        }.assemble(call.id)
        #expect(refused.withLock { $0 })

        let descriptor = try DurableFile.open(folder, flags: O_RDONLY | O_DIRECTORY)
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        await #expect(throws: RecordingAssemblyError.inUse) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }
        close(descriptor)
        try await RecordingAssembler(store: call.store).assemble(call.id)
    }

    @Test func aRecordingThatGrowsMeanwhileIsKept() async throws {
        let call = try await shortCall()
        let segment = call.folder.appending(path: "microphone-2.caf")

        await #expect(throws: RecordingAssemblyError.recordingChanged) {
            try await RecordingAssembler(store: call.store) { step in
                guard step == .written else { return }
                let handle = try FileHandle(forWritingTo: segment)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(count: 2_000))
            }.assemble(call.id)
        }

        #expect(try call.segments().count == 3)
        #expect(try await call.store.meeting(call.id).duration == 0)
    }

    @Test(arguments: [MeetingStore.recordingFile, MeetingStore.meetingFile])
    func aRecordingFromANewerBilbyIsLeftAlone(file: String) async throws {
        let call = try await shortCall(stopped: false)
        let url = call.folder.appending(path: file)
        let newer = try String(contentsOf: url, encoding: .utf8)
            .replacing("\"formatVersion\" : 1", with: "\"formatVersion\" : 2")
        try Data(newer.utf8).write(to: url)
        let files = try call.files()

        await #expect(throws: MeetingStoreError.newerFormat(call.id)) {
            try await RecordingAssembler(store: call.store).assemble(call.id)
        }

        #expect(try call.files() == files)
        #expect(try String(contentsOf: url, encoding: .utf8) == newer)
    }

    @Test func progressGoesUpToTheEnd() async throws {
        let call = try await shortCall()
        let reported = OSAllocatedUnfairLock(initialState: [Double]())

        try await RecordingAssembler(store: call.store).assemble(call.id) { value in
            reported.withLock { $0.append(value) }
        }

        let values = reported.withLock { $0 }
        #expect(values.count > 5)
        #expect(values == values.sorted())
        #expect(values.last == 1)
        #expect(values.allSatisfy { 0...1 ~= $0 })
    }

    @Test func eachMicrophoneAndTheCallEndUpAtTheSameLevel() async throws {
        let call = try await RecordedCall.start()
        let voice = Sound.speech(seconds: 8, seed: 2, rate: 48_000)
        try await call.record(.microphone, at: 0, vDSP.multiply(0.1, voice))
        try await call.record(.microphone, at: 10, voice)
        try await call.record(.system, at: 20, vDSP.multiply(2, Sound.speech(seconds: 8, seed: 1, rate: 48_000)))
        try await call.stop(at: 28)

        try await RecordingAssembler(store: call.store).assemble(call.id)

        let audio = try call.audio("audio.m4a")
        for part in [0..<8.0, 10..<18, 20..<28] { #expect(abs(audio.level(part) + 20) < 3) }
        #expect((audio.samples.map(abs).max() ?? 0) <= 1)
        let raw = try call.audio("microphone.m4a")
        #expect(abs(raw.level(10..<18) - raw.level(0..<8) - 20) < 0.5)
    }

    @Test func theEchoLeavesTheMixWithItsTrebleAndTheVoiceKeepsIts() async throws {
        let rate = 48_000
        let call = try await RecordedCall.start()
        let played = Sound.speech(seconds: 40, seed: 1, spoken: 0..<25, rate: rate)
        let voice = Sound.speech(seconds: 40, seed: 2, spoken: 30..<40, rate: rate)
        try await call.record(.system, at: 0, played)
        try await call.record(
            .microphone, at: 0,
            Sound.mix(Sound.echo(of: played, rate: rate), voice, Sound.roomNoise(seconds: 40, rate: rate)))
        try await call.stop(at: 40)
        let source = try await AudioWork().source(
            of: try await call.store.recording(for: call.id), in: call.folder)
        let url = Scratch.folder.appending(path: "voice.m4a")
        let microphone = try #require(source.tracks[.microphone])
        let system = try #require(source.tracks[.system])

        try await AudioWork().writeCleanedVoice(microphone: microphone, call: system, lasting: 40, to: url)
        try await AudioWork().writeTrack(
            microphone, lasting: 40, to: Scratch.folder.appending(path: "original.m4a")
        ) { _ in }

        let cleaned = try Playback(url)
        let original = try Playback(Scratch.folder.appending(path: "original.m4a"))
        for high in [false, true] {
            func level(_ audio: Playback, _ seconds: Range<Double>) -> Float {
                Sound.level(audio[seconds], above: high ? 9_000 : nil, rate: Playback.rate)
            }
            #expect(level(original, 2..<24) - level(cleaned, 2..<24) > 15, "above 9 kHz: \(high)")
            #expect(abs(level(original, 31..<39) - level(cleaned, 31..<39)) < 1, "above 9 kHz: \(high)")
        }
    }
}

extension AudioWork {
    fileprivate func writeCleanedVoice(
        microphone: [TrackSegment], call: [TrackSegment], lasting seconds: Int, to url: URL
    ) async throws {
        let count = seconds * EchoRemover.sampleRate
        let voice = try cleanVoice(
            microphone: microphone, call: call, slices: VoiceCleaner.slices(of: count, cutAt: [0]),
            in: url.deletingLastPathComponent()
        ) { _ in }
        let writer = try M4AWriter(creating: url, format: .playback)
        try await mix(
            voice, microphone: microphone, call: [], voiceGains: [1], callGain: 1, count: seconds * Playback.rate,
            to: writer
        ) { _ in }
        try await writer.finish()
    }
}

extension Sound {
    static func level(_ samples: [Float], above cutoff: Float?, rate: Int) -> Float {
        guard let cutoff else { return 10 * log10f(max(vDSP.meanSquare(samples), 1e-16)) }
        let middle = 64
        let kernel = (0...2 * middle).map { index -> Float in
            let distance = Float(index - middle)
            let corner = 2 * cutoff / Float(rate)
            let low = distance == 0 ? corner : sinf(.pi * corner * distance) / (.pi * distance)
            let window = 0.5 - 0.5 * cosf(.pi * Float(index) / Float(middle))
            return (distance == 0 ? 1 : 0) - low * window
        }
        return level(vDSP.convolve(samples, withKernel: kernel), above: nil, rate: rate)
    }
}
