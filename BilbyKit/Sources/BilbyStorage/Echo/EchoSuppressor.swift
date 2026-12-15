import Accelerate

final class EchoSuppressor {
    static let hop = frame / 2
    private static let log2Frame = 9
    private static let frame = 1 << log2Frame
    private static let bins = hop + 1
    private static let overestimate: Float = 2
    private static let floor = powf(10, -30 / 20)
    private static let decay = powf(10, -150 * Float(hop) / Float(EchoRemover.sampleRate) / 10)
    private static let minimumEcho = Float(frame) * 1e-6
    private static let minimumFrames = 50
    private static let maximumLeak: Float = 1

    private let residual: FrameAnalysis
    private let echo: FrameAnalysis
    private var lastResidual = [Float](repeating: 0, count: hop)
    private var lastEcho = [Float](repeating: 0, count: hop)
    private var overlap = [Float](repeating: 0, count: hop)
    private var echoPower = [Float](repeating: 0, count: bins)
    private var known = LeakHistogram(bins: bins)

    init() throws {
        let fft = try RealFFT(log2Count: Self.log2Frame)
        residual = FrameAnalysis(size: Self.frame, fft: fft)
        echo = FrameAnalysis(size: Self.frame, fft: fft)
    }

    func suppress(residual samples: [Float], echo estimate: [Float], isLast: Bool) -> [Float] {
        let length = samples.count + (isLast ? Self.hop : 0)
        let frames = (length + Self.hop - 1) / Self.hop
        let padding = [Float](repeating: 0, count: frames * Self.hop - samples.count)
        let paddedResidual = lastResidual + samples + padding
        let paddedEcho = lastEcho + estimate + padding
        let starts = stride(from: 0, to: frames * Self.hop, by: Self.hop)
        let leaks = leaks(residual: paddedResidual, echo: paddedEcho, starts: starts)

        var output = overlap + [Float](repeating: 0, count: frames * Self.hop)
        for start in starts {
            residual.analyze(paddedResidual, at: start)
            echo.analyze(paddedEcho, at: start)
            residual.multiply(by: gains(leaks: leaks))
            residual.addSynthesis(to: &output, at: start)
        }
        lastResidual = Array(paddedResidual.suffix(Self.hop))
        lastEcho = Array(paddedEcho.suffix(Self.hop))
        overlap = Array(output.suffix(Self.hop))
        return Array(output.prefix(length))
    }

    private func leaks(residual samples: [Float], echo estimate: [Float], starts: StrideTo<Int>) -> [Float] {
        var current = LeakHistogram(bins: Self.bins)
        for start in starts {
            residual.analyze(samples, at: start)
            echo.analyze(estimate, at: start)
            for bin in 0..<Self.bins where echo.power[bin] > Self.minimumEcho {
                current.add(residual.power[bin] / echo.power[bin], to: bin)
            }
        }
        known.add(current)
        return (0..<Self.bins).map { bin in
            let leak =
                current.median(of: bin, minimumCount: Self.minimumFrames) ?? known.median(of: bin, minimumCount: 1)
            return min(leak ?? 0, Self.maximumLeak)
        }
    }

    private func gains(leaks: [Float]) -> [Float] {
        (0..<Self.bins).map { bin in
            echoPower[bin] = max(leaks[bin] * echo.power[bin], Self.decay * echoPower[bin])
            return max(Self.floor, 1 - Self.overestimate * echoPower[bin] / max(residual.power[bin], 1e-20))
        }
    }
}

private struct LeakHistogram {
    private static let slots = 80
    private static let lowest: Float = -50

    private var counts: [Int]

    init(bins: Int) {
        counts = [Int](repeating: 0, count: bins * Self.slots)
    }

    mutating func add(_ leak: Float, to bin: Int) {
        let slot = min(Self.slots - 1, max(0, Int(10 * log10f(max(leak, 1e-20)) - Self.lowest)))
        counts[bin * Self.slots + slot] += 1
    }

    mutating func add(_ other: LeakHistogram) {
        for index in counts.indices { counts[index] += other.counts[index] }
    }

    func median(of bin: Int, minimumCount: Int) -> Float? {
        let row = counts[bin * Self.slots..<(bin + 1) * Self.slots]
        let total = row.reduce(0, +)
        guard total >= minimumCount else { return nil }
        var seen = 0
        for (slot, count) in row.enumerated() {
            seen += count
            if seen * 2 >= total { return powf(10, (Float(slot) + Self.lowest + 0.5) / 10) }
        }
        return nil
    }
}

private final class FrameAnalysis {
    private let half: Int
    private let fft: RealFFT
    private let window: [Float]
    private let frame: FloatBuffer
    private let spectrum: PackedSpectrum
    private let powers: FloatBuffer

    init(size: Int, fft: RealFFT) {
        self.fft = fft
        half = size / 2
        window = (0..<size).map { sqrtf(0.5 - 0.5 * cosf(2 * .pi * Float($0) / Float(size))) }
        frame = FloatBuffer(count: size)
        spectrum = PackedSpectrum(count: half)
        powers = FloatBuffer(count: half + 1)
    }

    var power: UnsafePointer<Float> { UnsafePointer(powers.pointer) }

    func analyze(_ samples: [Float], at start: Int) {
        precondition(start + frame.count <= samples.count)
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            vDSP_vmul(base + start, 1, window, 1, frame.pointer, 1, vDSP_Length(frame.count))
        }
        fft.forward(frame, into: spectrum)
        var split = spectrum.split
        vDSP_zvmags(&split, 1, powers.pointer, 1, vDSP_Length(half))
        powers.pointer[0] = spectrum.real.pointer[0] * spectrum.real.pointer[0]
        powers.pointer[half] = spectrum.imaginary.pointer[0] * spectrum.imaginary.pointer[0]
    }

    func multiply(by gains: [Float]) {
        let highest = spectrum.imaginary.pointer[0] * gains[half]
        vDSP_vmul(spectrum.real.pointer, 1, gains, 1, spectrum.real.pointer, 1, vDSP_Length(half))
        vDSP_vmul(spectrum.imaginary.pointer, 1, gains, 1, spectrum.imaginary.pointer, 1, vDSP_Length(half))
        spectrum.imaginary.pointer[0] = highest
    }

    func addSynthesis(to output: inout [Float], at start: Int) {
        precondition(start + frame.count <= output.count)
        let length = vDSP_Length(frame.count)
        fft.inverse(spectrum, into: frame)
        var scale = 1 / Float(2 * frame.count)
        vDSP_vmul(frame.pointer, 1, window, 1, frame.pointer, 1, length)
        vDSP_vsmul(frame.pointer, 1, &scale, frame.pointer, 1, length)
        output.withUnsafeMutableBufferPointer { target in
            guard let base = target.baseAddress else { return }
            vDSP_vadd(base + start, 1, frame.pointer, 1, base + start, 1, length)
        }
    }
}
