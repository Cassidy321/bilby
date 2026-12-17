import BilbyCore
import Foundation

enum RecordingNote: Hashable {
    case interrupted(at: Date)
    case outOfSpace(at: Date)
    case voiceMissing([DateInterval], isForLackOfMicrophone: Bool, isCallComplete: Bool)
    case callMissing([DateInterval], isVoiceComplete: Bool)
    case bothMissing([DateInterval])

    static func notes(
        of recording: Recording, lasting duration: TimeInterval, missing: RecordingGaps, heard: Set<Recording.Track>
    ) -> [RecordingNote] {
        ending(of: recording, lasting: duration) + gaps(missing, in: recording, heard: heard)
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
        _ missing: RecordingGaps, in recording: Recording, heard: Set<Recording.Track>
    ) -> [RecordingNote] {
        let voice = missing.voice.map { clockTimes(of: $0, in: recording) }
        let call = missing.call.map { clockTimes(of: $0, in: recording) }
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

    private static func clockTimes(of gap: ClosedRange<TimeInterval>, in recording: Recording) -> DateInterval {
        DateInterval(
            start: recording.startedAt.addingTimeInterval(gap.lowerBound),
            end: recording.startedAt.addingTimeInterval(gap.upperBound))
    }

    private static func isSame(_ one: DateInterval, _ other: DateInterval) -> Bool {
        abs(one.start.timeIntervalSince(other.start)) < RecordingGaps.shortest
            && abs(one.end.timeIntervalSince(other.end)) < RecordingGaps.shortest
    }
}
