import Accelerate
import Foundation

@testable import BilbyStorage

enum Sound {
    struct Random: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }

        mutating func next(in range: Range<Double>) -> Double {
            Double.random(in: range, using: &self)
        }

        mutating func noise() -> Float {
            Float.random(in: -1...1, using: &self)
        }
    }

    static let rate = EchoRemover.sampleRate

    static func speech(seconds: Int, seed: UInt64, spoken: Range<Int>? = nil, rate: Int = rate) -> [Float] {
        var random = Random(seed: seed)
        let spoken = spoken ?? 0..<seconds
        var smoothed: Float = 0
        var syllable: Float = 0
        return (0..<seconds * rate).map { index in
            if index % (rate / 5) == 0 { syllable = abs(random.noise()) }
            smoothed = 0.7 * smoothed + 0.3 * random.noise()
            let opening = sinf(.pi * Float(index % (rate / 5)) / Float(rate / 5))
            return spoken.contains(index / rate) ? 0.5 * syllable * opening * smoothed : 0
        }
    }

    static func roomNoise(seconds: Int, seed: UInt64 = 99, rate: Int = rate) -> [Float] {
        var random = Random(seed: seed)
        return (0..<seconds * rate).map { _ in 0.0002 * random.noise() }
    }

    static func echo(
        of call: [Float], delay: Double = 0.08, drift: Double = 0, room length: Double = 0.06, rate: Int = rate
    ) -> [Float] {
        var random = Random(seed: 7)
        let taps = Int(length * Double(rate))
        let room = [0.3] + (1..<taps).map { 0.1 * random.noise() * expf(-5 * Float($0) / Float(taps)) }
        let shift = Int(delay * Double(rate))
        let played = call.indices.map { index -> Float in
            let position = Double(index - shift) * (1 - drift)
            let base = Int(position.rounded(.down))
            guard base >= 0, base + 1 < call.count else { return 0 }
            let fraction = Float(position - Double(base))
            return call[base] * (1 - fraction) + call[base + 1] * fraction
        }
        let padded = [Float](repeating: 0, count: taps - 1) + played + [0]
        return vDSP.convolve(padded, withKernel: room)
    }

    static func mix(_ sounds: [Float]...) -> [Float] {
        sounds.dropFirst().reduce(sounds[0]) { vDSP.add($0, $1) }
    }
}
