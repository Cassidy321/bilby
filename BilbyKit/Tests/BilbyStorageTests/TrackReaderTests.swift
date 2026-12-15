import Accelerate
import BilbyAudio
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage

@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct TrackReaderTests {
    private func segment(_ samples: [Float], rate: Int, at start: TimeInterval = 0) throws -> TrackSegment {
        let url = Scratch.folder.appending(path: "\(UUID().uuidString).caf")
        let writer = try SegmentWriter(creating: url, sampleRate: Double(rate))
        try samples.withUnsafeBufferPointer { try writer.append($0, channels: 1) }
        try writer.close()
        return try #require(try TrackSegment(reading: url, from: start))
    }

    private func compressed(_ samples: [Float]) async throws -> TrackSegment {
        let url = Scratch.folder.appending(path: "\(UUID().uuidString).m4a")
        try await AudioWork().writeTrack(
            [try segment(samples, rate: 48_000)], lasting: Double(samples.count) / 48_000, to: url
        ) { _ in }
        return try #require(try TrackSegment(reading: url))
    }

    private func largestDifference(_ lhs: [Float], _ rhs: [Float]) -> Float {
        vDSP.maximumMagnitude(vDSP.subtract(lhs, rhs))
    }

    @Test(arguments: [16_000, 44_100]) func readingAgainFromTheMiddleGivesTheSameSound(rate: Int) async throws {
        let speech = Sound.speech(seconds: 12, seed: 1, rate: 48_000)
        for (segment, start) in [
            (try segment(speech, rate: 48_000, at: 0.1234), 0.1234), (try await compressed(speech), 0),
            (try segment(Sound.speech(seconds: 12, seed: 1, rate: 44_100), rate: 44_100, at: 0.1), 0.1),
        ] {
            let whole = try TrackReader([segment], rate: rate).samples(in: 0..<12 * rate)
            #expect(vDSP.rootMeanSquare(whole) > 0.01)
            let reader = TrackReader([segment], rate: rate)
            for second in [5, 0, 1, 9, 2, 3, 2] {
                let range = second * rate + 160..<(second + 1) * rate + 777
                let difference = largestDifference(try reader.samples(in: range), Array(whole[range]))
                #expect(difference < 1e-4, "\(segment.sampleRate) Hz from \(start) s, at \(second) s")
            }
        }
    }

    @Test func blocksOfAnySizeGiveTheSameSound() throws {
        let parts = [
            try segment(Sound.speech(seconds: 2, seed: 1, rate: 24_000), rate: 24_000, at: 0.5),
            try segment(Sound.speech(seconds: 2, seed: 2, rate: 48_000), rate: 48_000, at: 2.45),
            try segment(Sound.speech(seconds: 1, seed: 3, rate: 44_100), rate: 44_100, at: 6),
        ]
        let count = 8 * 16_000
        let whole = try TrackReader(parts, rate: 16_000).samples(in: 0..<count)

        for size in [1_777, 16_000, 50_000] {
            let reader = TrackReader(parts.reversed(), rate: 16_000)
            let blocks = try stride(from: 0, to: count, by: size).flatMap { start in
                try reader.samples(in: start..<min(start + size, count))
            }
            #expect(blocks == whole)
        }
        #expect(whole[..<8_000].allSatisfy { $0 == 0 })
        #expect(whole[(7 * 16_000)...].allSatisfy { $0 == 0 })
    }

    @Test func aFileThatShrinksWhileItIsReadIsRefused() throws {
        let segment = try segment(Sound.tone(5), rate: 48_000)
        try Data(contentsOf: segment.url).prefix(100_000).write(to: segment.url)

        #expect(throws: (any Error).self) {
            try TrackReader([segment], rate: 16_000).samples(in: 0..<5 * 16_000)
        }
    }

    @Test func eachSliceStartsWithASegmentOnAWholeFrame() {
        let slices = VoiceCleaner.slices(of: 100_000, startingAt: [0.42, 0, 3.1234, 3.1235, 900])

        #expect(slices == [0..<6_720, 6_720..<49_920, 49_920..<100_000])
        #expect(slices.allSatisfy { $0.lowerBound % PowerMeter.frame == 0 })
        #expect(VoiceCleaner.slices(of: 10, startingAt: []) == [0..<10])
        #expect(VoiceCleaner.slices(of: 10, startingAt: [1e300, -1e300, .infinity]) == [0..<10])
    }

    @Test func theCleanedVoiceIsTheSameLengthWhateverTheSlices() async throws {
        let microphone = [try segment(Sound.speech(seconds: 9, seed: 1, rate: 48_000), rate: 48_000, at: 0.3)]
        let count = 10 * EchoRemover.sampleRate + 37

        let (samples, levels) = try await AudioWork().cleaned(microphone, cutAt: [0.3, 4.001, 7], count: count)

        let original = try TrackReader(microphone, rate: EchoRemover.sampleRate).samples(in: 0..<count)
        #expect(samples.count == count)
        #expect(largestDifference(samples, original) < 2e-5)
        #expect(levels.before.count == 1_001)
        #expect(levels.after.count == 1_001)
        #expect(try FileManager.default.contentsOfDirectory(atPath: Scratch.folder.path).count == 1)
    }

    @Test func aMicrophoneWithoutSpeechKeepsTheLevelOfThePreviousOne() {
        let loud = [Float](repeating: 1e-2, count: 500)
        let noise = [Float](repeating: 1e-5, count: 500)
        let pauses = [Float](repeating: 1e-8, count: 100)
        let quiet = pauses + [Float](repeating: 1e-4, count: 400)
        let silent = [Float](repeating: 0, count: 500)
        let levels = silent + quiet + silent + loud

        let gains = Leveling.gains(of: EchoLevels(before: levels, after: levels), from: [0, 500, 1_000, 1_500])

        #expect(gains.count == 2_000)
        for (frame, decibels) in [(0, 20), (700, 20), (1_200, 20), (1_700, 0)] as [(Int, Float)] {
            #expect(abs(20 * log10f(gains[frame]) - decibels) < 0.1)
        }
        #expect(Leveling.gains(of: EchoLevels(before: noise, after: noise), from: []).allSatisfy { 1..<2 ~= $0 })
        let faint = pauses + [Float](repeating: 3e-6, count: 400)
        #expect(abs(20 * log10f(Leveling.gains(of: EchoLevels(before: faint, after: faint), from: [])[0]) - 30) < 0.1)
        #expect(Leveling.gains(of: EchoLevels(before: silent, after: silent), from: []) == silent.map { _ in 1 })
    }

    @Test func onlyLoudPeaksAreSoftened() {
        let samples: [Float] = [0, 0.5, -0.79, 0.9, -1.5, 8]

        let softened = Leveling.softened(samples)

        #expect(softened[..<3] == samples[..<3])
        #expect(zip(softened, softened.dropFirst()).allSatisfy { abs($0) <= abs($1) })
        #expect(softened.allSatisfy { abs($0) <= 1 })
        #expect(softened[4] < 0)
    }

    @Test func anEnvelopeMovesFromOneFrameToTheNext() {
        let envelope = Envelope(values: [1, 1, 0, 0.5])

        let whole = envelope.samples(in: 0..<800, rate: 16_000)
        let blocks = [0..<333, 333..<480, 480..<800].flatMap { envelope.samples(in: $0, rate: 16_000) }

        #expect(largestDifference(whole, blocks) < 1e-5)
        #expect(whole[..<240].allSatisfy { $0 == 1 })
        #expect(abs(whole[400]) < 0.01)
        #expect(abs(whole[320] - 0.5) < 0.01)
        #expect(whole[600...].allSatisfy { abs($0 - 0.5) < 0.01 })
        #expect(zip(whole, whole.dropFirst()).allSatisfy { abs($0 - $1) < 0.01 })
    }
}

extension AudioWork {
    fileprivate func cleaned(
        _ microphone: [TrackSegment], cutAt starts: [TimeInterval], count: Int
    ) throws -> ([Float], EchoLevels) {
        let voice = try cleanVoice(
            microphone: microphone, call: [], slices: VoiceCleaner.slices(of: count, startingAt: starts),
            in: Scratch.folder
        ) { _ in }
        return (try voice.samples.samples(in: 0..<voice.samples.count), voice.levels)
    }
}
