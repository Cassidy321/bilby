import BilbyCore
import Foundation

enum RecordingNote: Hashable {
    case interrupted(at: Date)
    case outOfSpace(at: Date)
    case callNeverHeard
    case voiceMissing([ClosedRange<TimeInterval>], isForLackOfMicrophone: Bool, isCallComplete: Bool)
    case callMissing([ClosedRange<TimeInterval>], isVoiceComplete: Bool)
    case bothMissing([ClosedRange<TimeInterval>])

    static func notes(
        of recording: Recording, lasting duration: TimeInterval, missing: RecordingGaps, heard: Set<Recording.Track>
    ) -> [RecordingNote] {
        let isCallNeverHeard = recording.heardNothingFromTheCall && !heard.contains(.system)
        return ending(of: recording, lasting: duration) + (isCallNeverHeard ? [.callNeverHeard] : [])
            + gaps(missing, in: recording, heard: heard, isCallNeverHeard: isCallNeverHeard)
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
        _ missing: RecordingGaps, in recording: Recording, heard: Set<Recording.Track>, isCallNeverHeard: Bool
    ) -> [RecordingNote] {
        let spans = { (source: SoundGap.Source) in missing.named.filter { $0.source == source }.map(\.span) }
        let (both, onlyVoice, onlyCall) = (spans(.both), spans(.voice), spans(.call))
        let isComplete = { (track: Recording.Track) in
            recording.stopReason == .user && heard.contains(track) && !recording.gaps.contains { $0.track == track }
        }
        var notes: [RecordingNote] = []
        if !both.isEmpty { notes.append(.bothMissing(both)) }
        if !onlyVoice.isEmpty {
            let isForLackOfMicrophone = !onlyVoice.contains { mine in missing.call.contains { $0.overlaps(mine) } }
            notes.append(
                .voiceMissing(
                    onlyVoice, isForLackOfMicrophone: isForLackOfMicrophone, isCallComplete: isComplete(.system)))
        }
        if !onlyCall.isEmpty, !isCallNeverHeard {
            notes.append(.callMissing(onlyCall, isVoiceComplete: isComplete(.microphone)))
        }
        return notes
    }
}
