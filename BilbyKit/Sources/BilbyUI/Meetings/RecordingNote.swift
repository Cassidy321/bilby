import BilbyCore
import Foundation

enum RecordingNote: Hashable {
    static let shortestGap: TimeInterval = 10

    case interrupted(at: Date)
    case outOfSpace(at: Date)
    case voiceMissing([DateInterval], isForLackOfMicrophone: Bool, isCallComplete: Bool)
    case callMissing([DateInterval], isVoiceComplete: Bool)
    case bothMissing([DateInterval])

    static func notes(
        of recording: Recording, lasting duration: TimeInterval, heard: Set<Recording.Track>
    ) -> [RecordingNote] {
        ending(of: recording, lasting: duration) + gaps(in: recording, lasting: duration, heard: heard)
    }

    private static func ending(of recording: Recording, lasting duration: TimeInterval) -> [RecordingNote] {
        let end = recording.startedAt.addingTimeInterval(duration)
        return switch recording.stopReason {
        case .interrupted: [.interrupted(at: end)]
        case .lowDisk: [.outOfSpace(at: end)]
        case .user, nil: []
        }
    }

    private static func gaps(
        in recording: Recording, lasting duration: TimeInterval, heard: Set<Recording.Track>
    ) -> [RecordingNote] {
        let voice = spans(missingFrom: .microphone, in: recording, lasting: duration)
        let call = spans(missingFrom: .system, in: recording, lasting: duration)
        let both = voice.compactMap { mine in
            call.first { isSame($0, mine) }.map {
                DateInterval(start: min($0.start, mine.start), end: max($0.end, mine.end))
            }
        }
        let onlyVoice = voice.filter { mine in !call.contains { isSame($0, mine) } }
        let onlyCall = call.filter { other in !voice.contains { isSame($0, other) } }
        let isComplete = { (track: Recording.Track) in
            recording.stopReason == .user && heard.contains(track) && !recording.gaps.contains { $0.track == track }
        }
        var notes: [RecordingNote] = []
        if !both.isEmpty { notes.append(.bothMissing(both)) }
        if !onlyVoice.isEmpty {
            let isForLackOfMicrophone = !onlyVoice.contains { mine in call.contains { $0.intersects(mine) } }
            notes.append(
                .voiceMissing(
                    onlyVoice, isForLackOfMicrophone: isForLackOfMicrophone, isCallComplete: isComplete(.system)))
        }
        if !onlyCall.isEmpty { notes.append(.callMissing(onlyCall, isVoiceComplete: isComplete(.microphone))) }
        return notes
    }

    private static func spans(
        missingFrom track: Recording.Track, in recording: Recording, lasting duration: TimeInterval
    ) -> [DateInterval] {
        let gaps = recording.gaps.filter { $0.track == track && $0.reason == .unavailable }
            .sorted { $0.start < $1.start }
        return gaps.reduce(into: [DateInterval]()) { spans, gap in
            let start = recording.startedAt.addingTimeInterval(max(0, gap.start))
            let end = max(start, recording.startedAt.addingTimeInterval(gap.end ?? duration))
            if let last = spans.last, start.timeIntervalSince(last.end) < shortestGap {
                spans[spans.count - 1] = DateInterval(start: last.start, end: max(last.end, end))
            } else {
                spans.append(DateInterval(start: start, end: end))
            }
        }.filter { $0.duration >= shortestGap }
    }

    private static func isSame(_ one: DateInterval, _ other: DateInterval) -> Bool {
        abs(one.start.timeIntervalSince(other.start)) < shortestGap
            && abs(one.end.timeIntervalSince(other.end)) < shortestGap
    }
}
