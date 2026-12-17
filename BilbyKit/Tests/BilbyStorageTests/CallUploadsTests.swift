import Accelerate
import BilbyCore
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyStorage

@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct CallUploadsTests {
    private let folder = Scratch.folder.appending(path: "uploads", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func assembled(microphone: [Float]?, call: [Float]?) async throws -> RecordedCall {
        let recorded = try await RecordedCall.start()
        if let microphone { try await recorded.record(.microphone, at: 0, microphone, rate: Sound.rate) }
        if let call { try await recorded.record(.system, at: 0, call, rate: Sound.rate) }
        try await recorded.stop(at: Double(max(microphone?.count ?? 0, call?.count ?? 0)) / Double(Sound.rate))
        try await RecordingAssembler(store: recorded.store).assemble(recorded.id)
        return recorded
    }

    private func track(_ seconds: Double, _ tones: (start: Double, length: Double, hertz: Float)...) -> [Float] {
        tones.reduce(into: Sound.silence(seconds, rate: Sound.rate)) { samples, tone in
            let sound = Sound.tone(tone.length, at: -40, hertz: tone.hertz, rate: Sound.rate)
            let start = Int(tone.start * Double(Sound.rate))
            samples.replaceSubrange(start..<start + sound.count, with: sound)
        }
    }

    private func prepare(_ call: RecordedCall, limit: Int? = nil) async throws -> [CallUpload] {
        let folder = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await CallUploads.prepare(call.id, from: call.store, limit: limit, in: folder)
    }

    private func sound(of chunk: CallUpload.Chunk) throws -> [Float] {
        let segment = try #require(try TrackSegment(reading: chunk.file))
        #expect(segment.sampleRate == AudioFormat.upload.sampleRate)
        return try TrackReader([segment], rate: Sound.rate).samples(in: 0..<segment.frames)
    }

    private func level(_ samples: [Float], _ seconds: Range<Double>) -> Float {
        let range = Int(seconds.lowerBound * Double(Sound.rate))..<Int(seconds.upperBound * Double(Sound.rate))
        return 10 * log10f(max(vDSP.meanSquare(samples[range]), 1e-16))
    }

    @Test func eachTrackLeavesWithoutItsSilencesAtAFairLevel() async throws {
        let voices = Sound.mix(track(40, (2, 3, 440), (30, 2, 440)), Sound.roomNoise(seconds: 40))
        let call = try await assembled(microphone: voices, call: track(40, (10, 4, 880)))

        let uploads = try await prepare(call)

        #expect(uploads.map(\.track) == [.microphone, .system])
        let voice = uploads[0]
        #expect(voice.map.passages.count == 2)
        #expect(abs(voice.map.uploadDuration - 7) < 0.1)
        let spoken = try sound(of: voice.chunks[0])
        #expect(abs(Double(spoken.count) / Double(Sound.rate) - voice.map.uploadDuration) < 0.01)
        for tone in [0.7..<3.3, 4.7..<6.3] { #expect(abs(level(spoken, tone) + 20) < 1) }
        for silence in [0..<0.4, 3.7..<4.3] { #expect(level(spoken, silence) < -45) }
        let second = voice.map.callTimes(from: 4.5, to: 6.5)
        #expect(abs(second.lowerBound - 30) < 0.05 && abs(second.upperBound - 32) < 0.05)
        #expect(uploads[1].map.passages.count == 1)
        #expect(uploads.allSatisfy { $0.chunks.count == 1 && $0.chunks[0].range == 0...$0.map.uploadDuration })
    }

    @Test func aSilentTrackLeavesNothing() async throws {
        let speech = track(10, (2, 3, 440))
        let noCall = try await prepare(try await assembled(microphone: speech, call: nil))
        let quietCall = try await prepare(
            try await assembled(microphone: speech, call: Sound.roomNoise(seconds: 10)))
        let noVoice = try await prepare(
            try await assembled(microphone: Sound.roomNoise(seconds: 10), call: speech))
        let nothing = try await prepare(
            try await assembled(microphone: Sound.roomNoise(seconds: 10), call: Sound.roomNoise(seconds: 10)))

        #expect(noCall.map(\.track) == [.microphone])
        #expect(quietCall.map(\.track) == [.microphone])
        #expect(noVoice.map(\.track) == [.system])
        #expect(nothing.isEmpty)
    }

    @Test func theCallHeardByTheMicrophoneIsNotSentAsTheVoice() async throws {
        let call = Sound.speech(seconds: 60, seed: 1, spoken: 2..<58)
        let microphone = Sound.mix(Sound.echo(of: call), Sound.roomNoise(seconds: 60))

        let uploads = try await prepare(try await assembled(microphone: microphone, call: call))

        let voice = uploads.first { $0.track == .microphone }?.map.uploadDuration ?? 0
        #expect(voice < 10)
        #expect(uploads.first { $0.track == .system }?.map.uploadDuration ?? 0 > 50)
    }

    @Test func aSecondMicrophoneIsHeardOverItsOwnNoise() async throws {
        func microphone(_ seconds: Int, voice: Float, noise: Float) -> [Float] {
            var samples = hiss(seconds, at: noise)
            let word = 4 * Sound.rate..<6 * Sound.rate
            samples.replaceSubrange(
                word, with: Sound.mix(Sound.tone(2, at: voice, rate: Sound.rate), Array(samples[word])))
            return samples
        }
        let recorded = try await RecordedCall.start()
        try await recorded.record(.microphone, at: 0, microphone(100, voice: -25, noise: -60), rate: Sound.rate)
        try await recorded.record(.microphone, at: 100, microphone(10, voice: -55, noise: -80), rate: Sound.rate)
        try await recorded.stop(at: 110)
        try await RecordingAssembler(store: recorded.store).assemble(recorded.id)

        let voice = try #require(try await prepare(recorded).first)

        try #require(voice.map.passages.count == 2)
        #expect(abs(voice.map.passages[0].callStart - 3.5) < 0.1)
        #expect(abs(voice.map.passages[1].callStart - 103.5) < 0.1)
        #expect(abs(voice.map.uploadDuration - 6) < 0.2)
    }

    private func hiss(_ seconds: Int, at decibels: Float) -> [Float] {
        let noise = Sound.roomNoise(seconds: seconds)
        return vDSP.multiply(powf(10, (decibels - level(noise, 0..<Double(seconds))) / 20), noise)
    }

    private func mutedAfter(_ microphone: [Float], call: [Float]) async throws -> [CallUpload] {
        let muted = Double(microphone.count) / Double(Sound.rate)
        let end = Double(call.count) / Double(Sound.rate)
        let recorded = try await RecordedCall.start()
        try await recorded.record(.microphone, at: 0, microphone, rate: Sound.rate)
        try await recorded.store.updateRecording(recorded.id) { try $0.openGap(.microphone, .muted, at: muted) }
        try await recorded.record(.system, at: 0, call, rate: Sound.rate)
        try await recorded.stop(at: end)
        try await RecordingAssembler(store: recorded.store).assemble(recorded.id)
        return try await prepare(recorded)
    }

    @Test func mutingDoesNotLetTheNoiseBeforeItThrough() async throws {
        let spoken = Sound.mix(track(34, (10, 2, 440), (22, 2, 440)), hiss(34, at: -65))

        let uploads = try await mutedAfter(spoken, call: track(64, (40, 4, 880)))

        let voice = try #require(uploads.first { $0.track == .microphone })
        #expect(voice.map.passages.count == 2)
        #expect(abs(voice.map.uploadDuration - 6) < 0.2)
    }

    @Test func mutingDoesNotLetTheEchoBeforeItThrough() async throws {
        let call = Sound.speech(seconds: 30, seed: 1)
        let echo = Array(Sound.mix(Sound.echo(of: call), Sound.roomNoise(seconds: 30)).prefix(6 * Sound.rate))

        let uploads = try await mutedAfter(echo, call: call)

        #expect(uploads.first { $0.track == .microphone }?.map.uploadDuration ?? 0 < 2)
        #expect(uploads.contains { $0.track == .system })
    }

    @Test func aTrackLargerThanTheLimitIsCutInItsQuietPlaces() async throws {
        let tones = (0..<12).map { (start: Double($0) * 5, length: 4.2, hertz: Float(440)) }
        let call = try await assembled(
            microphone: nil,
            call: tones.reduce(into: Sound.silence(60, rate: Sound.rate)) { samples, tone in
                let sound = Sound.tone(tone.length, at: -30, rate: Sound.rate)
                let start = Int(tone.start * Double(Sound.rate))
                samples.replaceSubrange(start..<start + sound.count, with: sound)
            })
        let limit = 130_000

        let upload = try #require(try await prepare(call, limit: limit).first)

        #expect(upload.chunks.count == 3)
        #expect(upload.chunks.first?.range.lowerBound == 0)
        #expect(upload.chunks.last?.range.upperBound == upload.map.uploadDuration)
        for (chunk, next) in zip(upload.chunks, upload.chunks.dropFirst()) {
            #expect(chunk.range.upperBound == next.range.lowerBound)
            let end = try sound(of: chunk).suffix(Sound.rate / 50)
            #expect(end.map(abs).max() ?? 1 < 0.05)
        }
        for chunk in upload.chunks {
            let length = chunk.range.upperBound - chunk.range.lowerBound
            #expect(abs(Double(try sound(of: chunk).count) / Double(Sound.rate) - length) < 0.01)
            #expect(try chunk.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max < limit)
        }
    }

    @Test(arguments: [1_000, 20_000, 130_000, 1_000_000, 25_000_000])
    func cutsNeverMeetNorExceedTheLimit(limit: Int) {
        let bytesPerSecond = Double(AudioFormat.upload.bitRate) / 8
        let duration = Double(limit) * 5 / bytesPerSecond
        let targets = ChunkPlanner.targetCuts(duration: duration, size: limit * 5, limit: limit)
        let reach = ChunkPlanner.reach(limit: limit)
        let bounds = [-reach] + targets + [duration + reach]

        for (start, end) in zip(bounds, bounds.dropFirst()) {
            #expect(end - start > 2 * reach)
            #expect((end - start) * bytesPerSecond < Double(limit))
        }
    }

    @Test func missingOrDamagedTracksAreNamedAsSuch() async throws {
        let call = try await assembled(microphone: track(5, (1, 2, 440)), call: track(5, (1, 2, 880)))
        try Data(repeating: 7, count: 5_000).write(to: call.store.url(of: .system, for: call.id))
        await #expect(throws: AudioTranscoderError.noAudioTrack) { _ = try await prepare(call) }

        for track in Recording.Track.allCases {
            try FileManager.default.removeItem(at: call.store.url(of: track, for: call.id))
        }
        await #expect(throws: AudioTranscoderError.noAudioTrack) { _ = try await prepare(call) }
    }

    @Test func cancellingStopsThePreparation() async throws {
        let call = try await assembled(microphone: track(20, (1, 18, 440)), call: track(20, (1, 18, 880)))
        let folder = folder

        let task = Task {
            try await CallUploads.prepare(call.id, from: call.store, limit: nil, in: folder) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func progressGrowsToTheEnd() async throws {
        let call = try await assembled(microphone: track(20, (1, 18, 440)), call: track(20, (1, 18, 880)))
        let seen = OSAllocatedUnfairLock(initialState: [Double]())

        _ = try await CallUploads.prepare(call.id, from: call.store, limit: nil, in: folder) { done in
            seen.withLock { $0.append(done) }
        }

        let shown = seen.withLock { $0 }
        #expect(shown == shown.sorted())
        #expect(shown.last == 1)
        #expect(shown.count > 5)
    }
}
