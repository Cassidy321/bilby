import BilbyCore
import BilbyStorage
import Foundation

struct TrackAnswer: Sendable {
    struct Part: Sendable {
        let range: ClosedRange<TimeInterval>
        let response: TranscriptionResponse
        let body: Data
    }

    let track: Recording.Track
    let map: TimeMap
    let parts: [Part]
    let plan: UploadPlan
    let elapsed: TimeInterval
}

enum CallTranscript {
    static let longSilence: TimeInterval = 2

    static func merge(_ answers: [TrackAnswer]) -> (segments: [Segment], timing: Timing, language: String?) {
        let responses = answers.flatMap(\.parts).map(\.response)
        let segments = answers.flatMap(segments).enumerated().sorted { left, right in
            let (first, second) = (left.element, right.element)
            if first.start != second.start { return first.start ?? 0 < second.start ?? 0 }
            if first.track != second.track { return first.track == .microphone }
            return left.offset < right.offset
        }
        return (
            segments.map(\.element), timing(of: responses),
            responses.lazy.filter { !$0.isBlank }.compactMap(\.language).first
        )
    }

    static func timing(of responses: [TranscriptionResponse]) -> Timing {
        responses.filter { !$0.isBlank }.map(\.timing).min() ?? .none
    }

    private static func segments(of answer: TrackAnswer) -> [Segment] {
        answer.parts.enumerated().flatMap { index, part in
            timed(part.response).flatMap { segment in
                placed(segment, of: answer, in: part.range).map { placed in
                    var labeled = placed
                    labeled.track = answer.track
                    labeled.speaker = segment.speaker.map { answer.parts.count > 1 ? "\(index + 1):\($0)" : $0 }
                    return labeled
                }
            }
        }
    }

    private static func timed(_ response: TranscriptionResponse) -> [Segment] {
        let segments = response.transcriptSegments.filter { !$0.text.allSatisfy(\.isWhitespace) }
        guard !response.hasTimedPassages, let first = response.words.first, let last = response.words.last,
            let text = response.text
        else { return segments }
        return [
            Segment(
                start: first.start, end: last.end, text: text,
                words: response.words.map { Word(start: $0.start, end: $0.end, text: $0.text) })
        ]
    }

    private static func placed(
        _ segment: Segment, of answer: TrackAnswer, in range: ClosedRange<TimeInterval>
    ) -> [Segment] {
        func inside(_ time: TimeInterval) -> TimeInterval {
            min(max(time + range.lowerBound, range.lowerBound), range.upperBound)
        }
        let words = (segment.words ?? []).map { word in
            let times = answer.map.callTimes(
                ofWordFrom: inside(word.start), to: inside(word.end), silenceAroundCuts: SpeechFinder.margin)
            return Word(start: times.lowerBound, end: times.upperBound, text: word.text)
        }
        let pieces = TimedText(segment.text).split(at: words, apart: longSilence)
        guard pieces.isEmpty, let start = segment.start, let end = segment.end else { return pieces }
        let times = answer.map.callTimes(
            from: inside(start), to: inside(end), silenceAroundCuts: SpeechFinder.margin)
        return [Segment(start: times.lowerBound, end: times.upperBound, text: segment.text)]
    }
}
