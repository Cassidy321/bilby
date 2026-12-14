extension SystemAudioCapture {
    struct LevelMeter {
        static let window: Double = 0.05

        let windowFrames: Int
        private(set) var latest: Float?
        private var sumOfSquares: Double = 0
        private var frames = 0

        init(sampleRate: Double) {
            windowFrames = max(1, Int((sampleRate * Self.window).rounded()))
        }

        mutating func add(_ interleaved: UnsafeBufferPointer<Float>, channels: Int) {
            guard channels > 0 else { return }
            for frame in 0..<interleaved.count / channels {
                var sum: Float = 0
                for channel in 0..<channels {
                    sum += interleaved[frame * channels + channel]
                }
                let sample = Double(SegmentWriter.sample(sum / Float(channels))) / Double(Int16.max)
                sumOfSquares += sample * sample
                frames += 1
                if frames == windowFrames {
                    latest = Float((sumOfSquares / Double(frames)).squareRoot())
                    sumOfSquares = 0
                    frames = 0
                }
            }
        }
    }
}
