import BilbyCore
import BilbyStorage
import Foundation

extension ChunkPlanner {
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
