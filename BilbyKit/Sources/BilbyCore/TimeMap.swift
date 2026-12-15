import Foundation

public struct TimeMap: Codable, Hashable, Sendable {
    public struct Passage: Codable, Hashable, Sendable {
        public let uploadStart: TimeInterval
        public let callStart: TimeInterval
        public let duration: TimeInterval
    }

    static let boundaryTolerance: TimeInterval = 0.001
    static let quietWindow: TimeInterval = 0.1
    static let engineError: TimeInterval = 0.25

    public let passages: [Passage]

    public init(joining passages: [Range<Int>], framesPerSecond: Int) {
        let rate = Double(framesPerSecond)
        var joined = 0
        self.passages = passages.map { frames in
            defer { joined += frames.count }
            return Passage(
                uploadStart: Double(joined) / rate, callStart: Double(frames.lowerBound) / rate,
                duration: Double(frames.count) / rate)
        }
    }

    public var uploadDuration: TimeInterval {
        passages.last.map { $0.uploadStart + $0.duration } ?? 0
    }

    public func callTimes(from start: TimeInterval, to end: TimeInterval) -> ClosedRange<TimeInterval> {
        let start = callTime(start, in: passages.last { $0.uploadStart <= start + Self.boundaryTolerance })
        let end = callTime(end, in: passages.last { $0.uploadStart < end - Self.boundaryTolerance })
        return start...max(start, end)
    }

    public func callTimes(
        from start: TimeInterval, to end: TimeInterval, silenceAroundCuts silence: TimeInterval
    ) -> ClosedRange<TimeInterval> {
        let joins = joins(from: start, to: end)
        guard let first = joins.first, let last = joins.last else { return callTimes(from: start, to: end) }
        let (before, after) = (first - start, end - last)
        let allowed = silence + Self.engineError
        let startsAfter = before <= allowed && (first < last || after > allowed || before <= after)
        let endsBefore = after <= allowed && (first < last || !startsAfter)
        return callTimes(from: startsAfter ? first : start, to: endsBefore ? last : end)
    }

    public func callTimes(
        ofWordFrom start: TimeInterval, to end: TimeInterval, silenceAroundCuts silence: TimeInterval
    ) -> ClosedRange<TimeInterval> {
        let joins = joins(from: start, to: end)
        let bounds = [start] + joins + [end]
        let spoken = zip(bounds, bounds.dropFirst()).enumerated().map { index, part in
            let before = index == 0 ? Self.engineError : silence
            let after = index == joins.count ? 0 : silence
            return (part: part, length: part.1 - part.0 - before - after)
        }
        guard !joins.isEmpty, let longest = spoken.reversed().max(by: { $0.length < $1.length }) else {
            return callTimes(from: start, to: end)
        }
        return callTimes(from: longest.part.0, to: longest.part.1)
    }

    private func joins(from start: TimeInterval, to end: TimeInterval) -> [TimeInterval] {
        passages.dropFirst().map(\.uploadStart).filter { start < $0 && $0 < end }
    }

    private func callTime(_ time: TimeInterval, in passage: Passage?) -> TimeInterval {
        guard let passage = passage ?? passages.first else { return time }
        return passage.callStart + min(max(time - passage.uploadStart, 0), passage.duration)
    }

    public func cut(
        around time: TimeInterval, within radius: TimeInterval = 30, levels: [Float], framesPerSecond: Int
    ) -> TimeInterval {
        let rate = Double(framesPerSecond)
        let joined = passages.flatMap { passage in
            let start = min(Int((passage.callStart * rate).rounded()), levels.count)
            return levels[start..<min(start + Int((passage.duration * rate).rounded()), levels.count)]
        }
        let window = max(1, Int((Self.quietWindow * rate).rounded()))
        let starts = (0..<max(0, joined.count - window + 1)).filter {
            abs(Double($0 + window / 2) / rate - time) <= radius
        }
        let quietest = starts.lazy
            .map { (middle: Double($0 + window / 2) / rate, energy: joined[$0..<$0 + window].reduce(0, +)) }
            .min { ($0.energy, abs($0.middle - time)) < ($1.energy, abs($1.middle - time)) }
        return quietest?.middle ?? min(max(time, 0), uploadDuration)
    }
}
