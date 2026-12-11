import BilbyCore
import Foundation

public enum ChunkPlanner {
    public static let margin = 0.9

    public static func targetCuts(duration: TimeInterval, size: Int, limit: Int?) -> [TimeInterval] {
        guard let limit, limit > 0, Double(size) > Double(limit) * margin, duration > 0 else { return [] }
        let count = Int((Double(size) / (Double(limit) * margin)).rounded(.up))
        return (1..<count).map { duration * Double($0) / Double(count) }
    }

    public static func ranges(duration: TimeInterval, cuts: [TimeInterval]) -> [ClosedRange<TimeInterval>] {
        let bounds = [0] + cuts.sorted() + [duration]
        return zip(bounds, bounds.dropFirst()).map { $0...$1 }
    }

    public static func merge(_ parts: [(offset: TimeInterval, response: TranscriptionResponse)]) -> (
        segments: [Segment], timing: Timing, language: String?
    ) {
        let chunked = parts.count > 1
        let segments = parts.enumerated().flatMap { index, part in
            part.response.transcriptSegments.map { segment in
                var shifted = segment
                shifted.start = segment.start.map { $0 + part.offset }
                shifted.end = segment.end.map { $0 + part.offset }
                shifted.speaker = segment.speaker.map { chunked ? "\(index + 1):\($0)" : $0 }
                shifted.words = segment.words?.map {
                    Word(start: $0.start + part.offset, end: $0.end + part.offset, text: $0.text)
                }
                return shifted
            }
        }
        let timing = parts.map(\.response.timing).min() ?? .none
        return (segments, timing, parts.lazy.compactMap(\.response.language).first)
    }
}
