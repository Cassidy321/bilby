import Accelerate

struct PowerMeter {
    static let frame = EchoRemover.sampleRate / 100

    private var powers: [Float] = []
    private var pending: [Float] = []

    mutating func add(_ samples: [Float]) {
        pending += samples
        let complete = pending.count / Self.frame * Self.frame
        for start in stride(from: 0, to: complete, by: Self.frame) {
            powers.append(vDSP.meanSquare(pending[start..<start + Self.frame]))
        }
        pending.removeFirst(complete)
    }

    func levels() -> [Float] {
        pending.isEmpty ? powers : powers + [vDSP.meanSquare(pending)]
    }
}
