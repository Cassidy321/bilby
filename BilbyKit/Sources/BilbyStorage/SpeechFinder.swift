import BilbyCore
import Foundation

public struct Speech: Hashable, Sendable {
    public let level: Float
    public let map: TimeMap
}

public enum SpeechFinder {
    public static let levelsPerSecond = 100
    public static let margin: TimeInterval = 0.5

    static let levelsPerFrame = 2
    static let audibleLevel: Float = -60
    static let levelRange: Float = 25
    static let speechRange: Float = 35
    static let aboveBackground: Float = 10
    static let belowSpeech: Float = 12
    static let echoReduction: Float = 6
    static let neighborReach = 5
    static let speakingNeighbors = 5
    static let marginFrames = Int(margin * Double(levelsPerSecond / levelsPerFrame))
    static let surroundingFrames = 100

    public static func speech(
        in levels: [Float], beforeEchoRemoval original: [Float]? = nil, from starts: [Int] = []
    ) -> Speech? {
        let frames = decibels(levels)
        guard let level = speechLevel(in: frames) else { return nil }

        let untouched = original.map(decibels) ?? frames
        let isUntouched = frames.indices.map { index in
            index >= untouched.count || untouched[index] - frames[index] <= echoReduction
        }
        let lowest = min(level - speechRange, audibleLevel)
        let thresholds = frames.indices.split(at: starts.map { $0 / levelsPerFrame }).flatMap { part in
            let background = original == nil ? nil : background(of: part.filter { isUntouched[$0] }.map { frames[$0] })
            let threshold = background.map { threshold(for: Array(frames[part]), over: $0) } ?? lowest
            return repeatElement(max(lowest, threshold), count: part.count)
        }
        let loud = frames.indices.map { frames[$0] > thresholds[$0] && isUntouched[$0] }
        let passages = widened(sustained(loud), by: marginFrames).map { passage in
            passage.lowerBound * levelsPerFrame..<min(passage.upperBound * levelsPerFrame, levels.count)
        }
        guard !passages.isEmpty else { return nil }
        return Speech(level: level, map: TimeMap(joining: passages, framesPerSecond: levelsPerSecond))
    }

    private static func threshold(for frames: [Float], over background: Float) -> Float {
        let highest = speechLevel(in: frames).map { $0 - belowSpeech } ?? audibleLevel
        return min(background + aboveBackground, highest)
    }

    private static func background(of frames: [Float]) -> Float? {
        frames.isEmpty ? nil : frames.sorted()[frames.count / 10]
    }

    private static func decibels(_ levels: [Float]) -> [Float] {
        stride(from: 0, to: levels.count, by: levelsPerFrame).map { start in
            let pair = levels[start..<min(start + levelsPerFrame, levels.count)]
            return 10 * log10(max(pair.reduce(0, +) / Float(pair.count), 1e-16))
        }
    }

    private static func speechLevel(in frames: [Float]) -> Float? {
        let audible = widened(sustained(frames.map { $0 > audibleLevel }), by: surroundingFrames)
            .flatMap { frames[$0] }
        guard !audible.isEmpty else { return nil }
        let loudest = audible.sorted()[audible.count * 95 / 100]
        let spoken = audible.filter { $0 > loudest - levelRange }
        return 10 * log10(spoken.reduce(0) { $0 + pow(10, $1 / 10) } / Float(spoken.count))
    }

    private static func sustained(_ loud: [Bool]) -> [Bool] {
        loud.indices.map { index in
            let nearby = loud[max(0, index - neighborReach)...min(loud.count - 1, index + neighborReach)]
            return loud[index] && nearby.count(where: { $0 }) >= speakingNeighbors
        }
    }

    private static func widened(_ speaking: [Bool], by margin: Int) -> [Range<Int>] {
        var passages: [Range<Int>] = []
        for frame in speaking.indices where speaking[frame] {
            let start = max(0, frame - margin)
            let end = min(speaking.count, frame + margin + 1)
            if let last = passages.last, start <= last.upperBound {
                passages[passages.count - 1] = last.lowerBound..<end
            } else {
                passages.append(start..<end)
            }
        }
        return passages
    }
}
