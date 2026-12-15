import Accelerate
import Foundation

enum Leveling {
    static let target: Float = -20
    static let highestGain: Float = 30
    static let loudestBackground: Float = -45
    static let ceiling = powf(10, -2 / 20)

    static func gain(after: [Float], before: [Float]) -> Float? {
        guard let speech = SpeechFinder.speech(in: after, beforeEchoRemoval: before) else { return nil }
        let wanted = min(target - speech.level, highestGain)
        guard let background = background(after: after, before: before) else { return powf(10, wanted / 20) }
        return powf(10, min(wanted, max(0, loudestBackground - background)) / 20)
    }

    private static func background(after: [Float], before: [Float]) -> Float? {
        let untouched = zip(after, before).filter { $0 > 1e-9 && $1 < 4 * $0 }.map(\.0).sorted()
        return untouched.isEmpty ? nil : 10 * log10f(untouched[untouched.count / 10])
    }

    static func gains(of levels: EchoLevels, from starts: [Int]) -> [Float] {
        let count = levels.after.count
        let bounds = [0] + Set(starts).filter { $0 > 0 && $0 < count }.sorted() + [count]
        let parts = zip(bounds, bounds.dropFirst()).map { start, end in
            let gain = gain(after: Array(levels.after[start..<end]), before: Array(levels.before[start..<end]))
            return (length: end - start, gain: gain)
        }
        var last = parts.compactMap(\.gain).first ?? 1
        return parts.flatMap { part in
            last = part.gain ?? last
            return repeatElement(last, count: part.length)
        }
    }

    static func softened(_ samples: [Float]) -> [Float] {
        guard vDSP.maximumMagnitude(samples) > ceiling else { return samples }
        let room = 1 - ceiling
        return samples.map { sample in
            let excess = abs(sample) - ceiling
            guard excess > 0 else { return sample }
            return copysignf(ceiling + room * tanhf(excess / room), sample)
        }
    }
}

struct Envelope {
    let values: [Float]

    func samples(in range: Range<Int>, rate: Int) -> [Float] {
        guard let last = values.indices.last else { return [Float](repeating: 1, count: range.count) }
        let frame = Double(rate / SpeechFinder.levelsPerSecond)
        let first = (Double(range.lowerBound) + 0.5) / frame - 0.5
        let base = Int(first.rounded(.down))
        let reach = Int((Double(range.count) / frame).rounded(.up)) + 2
        let nearby = (base..<base + reach).map { values[min(max($0, 0), last)] }
        let positions = vDSP.ramp(
            withInitialValue: Float(first - Double(base)), increment: Float(1 / frame), count: range.count)
        return vDSP.linearInterpolate(elementsOf: nearby, using: positions)
    }
}

extension AudioWork {
    func levels(
        of track: [TrackSegment], count: Int, progress: (Double) -> Void = { _ in }
    ) throws -> [Float] {
        let reader = TrackReader(track, rate: EchoRemover.sampleRate)
        var meter = PowerMeter()
        for start in stride(from: 0, to: count, by: EchoRemover.sampleRate) {
            try Task.checkCancellation()
            let end = min(start + EchoRemover.sampleRate, count)
            meter.add(try reader.samples(in: start..<end))
            progress(Double(end) / Double(count))
        }
        return meter.levels()
    }

    func mix(
        _ voice: CleanedVoice, microphone: [TrackSegment], call: [TrackSegment], voiceGains: [Float], callGain: Float,
        count: Int, to writer: M4AWriter, progress: (Double) -> Void
    ) async throws {
        let rate = Int(AudioFormat.playback.sampleRate)
        let voiceRate = EchoRemover.sampleRate
        let kept = Envelope(
            values: zip(voice.levels.before, voice.levels.after).map { before, after in
                min(1, after / max(before, 1e-12))
            })
        let gains = Envelope(values: voiceGains)
        let full = TrackReader(microphone, rate: rate)
        let narrow = TrackReader(microphone, rate: voiceRate)
        let played = TrackReader(call, rate: rate)

        var next = 0
        let correction = try Resampler(from: Double(voiceRate), to: Double(rate)) {
            guard next < voice.samples.count else { return nil }
            let block = next..<min(next + voiceRate, voice.samples.count)
            next = block.upperBound
            let original = vDSP.multiply(kept.samples(in: block, rate: voiceRate), try narrow.samples(in: block))
            return vDSP.subtract(try voice.samples.samples(in: block), original)
        }

        for start in stride(from: 0, to: count, by: rate) {
            try Task.checkCancellation()
            let block = start..<min(start + rate, count)
            let original = vDSP.multiply(kept.samples(in: block, rate: rate), try full.samples(in: block))
            let cleaned = vDSP.add(original, try correction.samples(block.count))
            let leveled = vDSP.multiply(cleaned, gains.samples(in: block, rate: rate))
            let mixed = vDSP.add(leveled, vDSP.multiply(callGain, try played.samples(in: block)))
            try await writer.append(Leveling.softened(mixed))
            progress(Double(block.upperBound) / Double(count))
        }
    }
}
