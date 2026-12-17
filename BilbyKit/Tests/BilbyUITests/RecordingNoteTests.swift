import BilbyCore
import Foundation
import Testing

@testable import BilbyUI

struct RecordingNoteTests {
    private typealias Gap = (
        track: Recording.Track, reason: Recording.Gap.Reason, range: ClosedRange<TimeInterval>
    )

    private let start = Date(timeIntervalSince1970: 1_797_000_000)

    private func notes(
        of gaps: [Gap], stopped reason: Recording.StopReason = .user, lasting duration: TimeInterval = 1_320,
        heard: Set<Recording.Track> = Set(Recording.Track.allCases)
    ) throws -> [RecordingNote] {
        var recording = Recording(startedAt: start)
        for gap in gaps {
            try recording.openGap(gap.track, gap.reason, at: gap.range.lowerBound)
            recording.closeGap(gap.track, at: gap.range.upperBound)
        }
        recording.stop(reason, at: duration)
        return RecordingNote.notes(
            of: recording, lasting: duration, missing: RecordingGaps(in: recording, lasting: duration), heard: heard)
    }

    private func span(_ from: TimeInterval, _ to: TimeInterval) -> DateInterval {
        DateInterval(start: start.addingTimeInterval(from), end: start.addingTimeInterval(to))
    }

    private func clock(_ seconds: TimeInterval) -> String {
        Wording.clock(start.addingTimeInterval(seconds))
    }

    @Test func aShortSwitchOfMicrophoneIsNotAnnounced() throws {
        #expect(try notes(of: [(.microphone, .unavailable, 540...549.9)]).isEmpty)
        #expect(try notes(of: [(.microphone, .unavailable, 540...550)]).count == 1)
    }

    @Test func aLongGapIsAnnouncedWithClockTimes() throws {
        let voice = try notes(of: [(.microphone, .unavailable, 540...960)])
        #expect(voice == [.voiceMissing([span(540, 960)], isForLackOfMicrophone: true, isCallComplete: true)])
        let times = localized("from \(clock(540)) to \(clock(960))")
        let missing = localized("Your voice is missing \(times): no microphone.")
        #expect(voice.map(RecordingText.note) == ["\(missing) \(localized("The call is complete."))"])

        let call = try notes(of: [(.system, .unavailable, 540...960)])
        #expect(call == [.callMissing([span(540, 960)], isVoiceComplete: true)])
        #expect(
            call.map(RecordingText.note) == [
                "\(localized("The call is missing \(times).")) \(localized("Your voice is complete."))"
            ])
    }

    @Test(arguments: [Recording.Gap.Reason.muted, .paused])
    func mutingIsNotAnnouncedAsAGap(reason: Recording.Gap.Reason) throws {
        #expect(try notes(of: [(.microphone, reason, 100...900)]).isEmpty)
    }

    @Test func gapsCloseToEachOtherAreOne() throws {
        #expect(
            try notes(of: [(.microphone, .unavailable, 60...66), (.microphone, .unavailable, 75...190)]) == [
                .voiceMissing([span(60, 190)], isForLackOfMicrophone: true, isCallComplete: true)
            ])
        #expect(try notes(of: [(.microphone, .unavailable, 60...66), (.microphone, .unavailable, 76...82)]).isEmpty)
    }

    @Test func severalGapsMakeOneSentence() throws {
        let gaps = try notes(of: [(.microphone, .unavailable, 60...180), (.microphone, .unavailable, 605...617)])
        #expect(
            gaps == [.voiceMissing([span(60, 180), span(605, 617)], isForLackOfMicrophone: true, isCallComplete: true)])
        let text = try #require(gaps.first.map(RecordingText.note))
        #expect(text.contains(localized("from \(clock(60)) to \(clock(180))")))
        #expect(text.contains(localized("for \(Wording.audioLength(12)) at \(clock(605))")))
    }

    @Test func aMacThatSleptIsNotAMissingMicrophone() throws {
        let gaps = try notes(of: [(.microphone, .unavailable, 300...601), (.system, .unavailable, 301...604)])
        #expect(gaps == [.bothMissing([span(300, 604)])])
    }

    @Test func aMicrophoneLateAfterTheSleepIsNotCalledMissing() throws {
        let gaps = try notes(of: [(.microphone, .unavailable, 300...914), (.system, .unavailable, 300...902)])
        #expect(
            gaps == [
                .voiceMissing([span(300, 914)], isForLackOfMicrophone: false, isCallComplete: false),
                .callMissing([span(300, 902)], isVoiceComplete: false),
            ])
    }

    @Test func theOtherSideIsOnlyCalledCompleteWhenItIs() throws {
        let gap: Gap = (.microphone, .unavailable, 60...180)
        let alone = RecordingNote.voiceMissing([span(60, 180)], isForLackOfMicrophone: true, isCallComplete: false)
        #expect(try notes(of: [gap], heard: []) == [alone])
        #expect(try notes(of: [gap], heard: [.microphone]) == [alone])
        #expect(try notes(of: [gap, (.system, .unavailable, 300...309)]) == [alone])
        #expect(try notes(of: [gap], stopped: .interrupted).last == alone)
        #expect(try notes(of: [gap], stopped: .lowDisk).last == alone)

        let call = RecordingNote.callMissing([span(600, 720)], isVoiceComplete: false)
        #expect(try notes(of: [gap, (.system, .unavailable, 600...720)]) == [alone, call])
        #expect(try notes(of: [(.microphone, .muted, 60...180), (.system, .unavailable, 600...720)]) == [call])
    }

    @Test func aRecordingThatEndedByItselfSaysWhen() throws {
        let end = start.addingTimeInterval(1_320)
        #expect(try notes(of: [], stopped: .interrupted) == [.interrupted(at: end)])
        #expect(try notes(of: [], stopped: .lowDisk) == [.outOfSpace(at: end)])
        #expect(try notes(of: []).isEmpty)
    }
}
