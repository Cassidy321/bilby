import Accelerate

struct EchoReference {
    static let lead = EchoRemover.sampleRate / 200

    private var call: SampleWindow
    private let delay: Int
    private let drift: Double

    init(call: SampleWindow, alignment: EchoAlignment) {
        self.call = call
        delay = Int(alignment.lag.rounded()) - Self.lead
        drift = abs(alignment.drift * Double(call.count)) >= 0.5 ? alignment.drift : 0
    }

    mutating func samples(for range: Range<Int>) throws -> [Float] {
        let first = range.lowerBound - delay - EchoCanceller.taps + 1
        let wanted = first..<first + range.count + EchoCanceller.taps
        guard drift != 0 else { return try call.samples(in: wanted) }

        func position(_ index: Int) -> Double { Double(index) * (1 - drift) }
        let start = Int(position(wanted.lowerBound).rounded(.down)) - 1
        let end = Int(position(wanted.upperBound).rounded(.down)) + 3
        let source = try call.samples(in: start..<end)
        return wanted.map { index in
            let position = position(index)
            let whole = position.rounded(.down)
            let base = Int(whole) - start
            return Self.interpolate(
                source[base - 1], source[base], source[base + 1], source[base + 2], at: Float(position - whole))
        }
    }

    private static func interpolate(_ p0: Float, _ p1: Float, _ p2: Float, _ p3: Float, at fraction: Float) -> Float {
        let a = -0.5 * p0 + 1.5 * p1 - 1.5 * p2 + 0.5 * p3
        let b = p0 - 2.5 * p1 + 2 * p2 - 0.5 * p3
        let c = -0.5 * p0 + 0.5 * p2
        return ((a * fraction + b) * fraction + c) * fraction + p1
    }
}

final class EchoCanceller {
    static let taps = 1024
    private static let step: Float = 0.2
    private static let regularization = Float(taps) * 1e-5
    private static let energyRefresh = 4096
    private static let errorSmoothing: Float = 1 / 512

    private let weights = FloatBuffer(count: taps)
    private var errorPower: Float = 0

    func cancel(microphone: [Float], reference: [Float]) -> (residual: [Float], echo: [Float]) {
        precondition(reference.count == microphone.count + Self.taps)
        let length = vDSP_Length(Self.taps)
        let filter = weights.pointer
        var residual = microphone
        var echo = [Float](repeating: 0, count: microphone.count)
        reference.withUnsafeBufferPointer { source in
            guard let start = source.baseAddress else { return }
            var energy: Float = 0
            var errorPower = errorPower
            defer { self.errorPower = errorPower }
            for index in microphone.indices {
                let played = start + index
                if index % Self.energyRefresh == 0 { vDSP_svesq(played, 1, &energy, length) }
                var predicted: Float = 0
                vDSP_dotpr(played, 1, filter, 1, &predicted, length)
                let error = microphone[index] - predicted
                residual[index] = error
                echo[index] = predicted
                errorPower += (error * error - errorPower) * Self.errorSmoothing
                let expected = max(energy, 0) + Float(Self.taps) * errorPower + Self.regularization
                var scale = Self.step * error / expected
                vDSP_vsma(played, 1, &scale, filter, 1, filter, 1, length)
                energy += played[Self.taps] * played[Self.taps] - played[0] * played[0]
            }
        }
        return (residual, echo)
    }
}
