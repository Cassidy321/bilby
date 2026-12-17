import BilbyCore
import Foundation

struct RecordingGaps: Equatable {
    static let shortest: TimeInterval = 10

    var voice: [ClosedRange<TimeInterval>] = []
    var call: [ClosedRange<TimeInterval>] = []

    var all: [ClosedRange<TimeInterval>] {
        Self.merged(voice + call) { $0 <= 0 }
    }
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
