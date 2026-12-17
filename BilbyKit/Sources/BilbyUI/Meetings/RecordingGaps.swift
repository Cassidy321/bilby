import BilbyCore
import Foundation

struct RecordingGaps: Equatable, Sendable {
    static let shortest: TimeInterval = 10

    var voice: [ClosedRange<TimeInterval>] = []
    var call: [ClosedRange<TimeInterval>] = []

    var all: [ClosedRange<TimeInterval>] {
        Self.merged(voice + call) { $0 <= 0 }
    }

    var named: [SoundGap] {
        let both = voice.compactMap { mine in
            call.first { Self.isSame($0, mine) }.map {
                min($0.lowerBound, mine.lowerBound)...max($0.upperBound, mine.upperBound)
            }
        }
        let onlyVoice = voice.filter { mine in !call.contains { Self.isSame($0, mine) } }
        let onlyCall = call.filter { other in !voice.contains { Self.isSame($0, other) } }
        return
            (both.map { SoundGap(source: .both, span: $0) }
            + onlyVoice.map { SoundGap(source: .voice, span: $0) }
            + onlyCall.map { SoundGap(source: .call, span: $0) })
            .sorted { $0.span.lowerBound < $1.span.lowerBound }
    }

    private static func isSame(_ one: ClosedRange<TimeInterval>, _ other: ClosedRange<TimeInterval>) -> Bool {
        abs(one.lowerBound - other.lowerBound) < shortest && abs(one.upperBound - other.upperBound) < shortest
    }
}

struct SoundGap: Equatable, Sendable {
    enum Source {
        case voice
        case call
        case both
    }

    let source: Source
    let span: ClosedRange<TimeInterval>
}

extension RecordingGaps {
    init(in recording: Recording, lasting duration: TimeInterval) {
        voice = Self.spans(missingFrom: .microphone, in: recording, lasting: duration)
        call = Self.spans(missingFrom: .system, in: recording, lasting: duration)
    }

    private static func spans(
        missingFrom track: Recording.Track, in recording: Recording, lasting duration: TimeInterval
    ) -> [ClosedRange<TimeInterval>] {
        let gaps = recording.gaps.filter { $0.track == track && $0.reason == .unavailable }.map { gap in
            let start = max(0, gap.start)
            return start...max(start, gap.end ?? duration)
        }
        return merged(gaps) { $0 < shortest }.filter { $0.upperBound - $0.lowerBound >= shortest }
    }

    private static func merged(
        _ gaps: [ClosedRange<TimeInterval>], when joins: (TimeInterval) -> Bool
    ) -> [ClosedRange<TimeInterval>] {
        gaps.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { spans, gap in
            if let last = spans.last, joins(gap.lowerBound - last.upperBound) {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, gap.upperBound)
            } else {
                spans.append(gap)
            }
        }
    }
}
