import Foundation

struct MicrophoneLevelMeter {
    static let window: TimeInterval = 0.05
    static let interval: TimeInterval = 0.05
    private static let slack: TimeInterval = 0.001

    private var windowFrames = 0
    private var squares: Double = 0
    private var frames = 0
    private var loudest: Float?
    private var publishedAt: TimeInterval?

    mutating func add(_ samples: ArraySlice<Float>, sampleRate: Double) {
        let size = max(1, Int((sampleRate * Self.window).rounded()))
        if size != windowFrames {
            windowFrames = size
            squares = 0
            frames = 0
        }
        for sample in samples {
            let value = sample.isNaN ? 0 : Double(min(abs(sample), 1))
            squares += value * value
            frames += 1
            if frames == windowFrames {
                loudest = max(loudest ?? 0, Float((squares / Double(frames)).squareRoot()))
                squares = 0
                frames = 0
            }
        }
    }

    mutating func level(at now: TimeInterval) -> Float? {
        guard let loudest else { return nil }
        if let publishedAt, now - publishedAt < Self.interval - Self.slack { return nil }
        self.loudest = nil
        publishedAt = now
        return loudest
    }
}
