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
        heard: Set<Recording.Track> = Set(Recording.Track.allCases), callNeverHeard: Bool = false
    ) throws -> [RecordingNote] {
        var recording = Recording(startedAt: start)
        recording.heardNothingFromTheCall = callNeverHeard
        for gap in gaps {
            try recording.openGap(gap.track, gap.reason, at: gap.range.lowerBound)
            recording.closeGap(gap.track, at: gap.range.upperBound)
        }
        recording.stop(reason, at: duration)
        return RecordingNote.notes(
            of: recording, lasting: duration, missing: RecordingGaps(in: recording, lasting: duration), heard: heard)
    }

    private func said(_ note: RecordingNote) -> String {
        String(TimeLink.text(RecordingText.note(note)).characters)
    }

    @Test func aShortSwitchOfMicrophoneIsNotAnnounced() throws {
        #expect(try notes(of: [(.microphone, .unavailable, 540...549.9)]).isEmpty)
        #expect(try notes(of: [(.microphone, .unavailable, 540...550)]).count == 1)
    }

    @Test func aLongGapIsAnnouncedWithItsPlaceInTheAudio() throws {
        let voice = try notes(of: [(.microphone, .unavailable, 540...960)])
        #expect(voice == [.voiceMissing([540...960], isForLackOfMicrophone: true, isCallComplete: true)])
        let times = localized("from \("9:00") to \("16:00")")
        let missing = localized("Your voice is missing \(times): no microphone.")
        #expect(voice.map(said) == ["\(missing) \(localized("The call is complete."))"])

        let call = try notes(of: [(.system, .unavailable, 540...960)])
        #expect(call == [.callMissing([540...960], isVoiceComplete: true)])
        #expect(
            call.map(said) == [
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
                .voiceMissing([60...190], isForLackOfMicrophone: true, isCallComplete: true)
            ])
        #expect(try notes(of: [(.microphone, .unavailable, 60...66), (.microphone, .unavailable, 76...82)]).isEmpty)
    }

    @Test func severalGapsMakeOneSentence() throws {
        let gaps = try notes(of: [(.microphone, .unavailable, 60...180), (.microphone, .unavailable, 605...617)])
        #expect(
            gaps == [.voiceMissing([60...180, 605...617], isForLackOfMicrophone: true, isCallComplete: true)])
        let text = try #require(gaps.first.map(said))
        #expect(text.contains(localized("from \("1:00") to \("3:00")")))
        #expect(text.contains(localized("from \("10:05") to \("10:17")")))
    }

    @Test func theTimesOfAGapLeadToTheAudio() throws {
        let note = try #require(try notes(of: [(.microphone, .unavailable, 112.4...137.9)]).first)
        let links = TimeLink.text(RecordingText.note(note)).runs[\.link].compactMap { $0.0 }
        #expect(links.map(TimeLink.time) == [112.4, 137.9])
        #expect(TimeLink.time(of: try #require(URL(string: "https://example.org"))) == nil)
    }

    @Test func aMacThatSleptIsNotAMissingMicrophone() throws {
        let gaps = try notes(of: [(.microphone, .unavailable, 300...601), (.system, .unavailable, 301...604)])
        #expect(gaps == [.bothMissing([300...604])])
    }

    @Test func aMicrophoneLateAfterTheSleepIsNotCalledMissing() throws {
        let gaps = try notes(of: [(.microphone, .unavailable, 300...914), (.system, .unavailable, 300...902)])
        #expect(
            gaps == [
                .voiceMissing([300...914], isForLackOfMicrophone: false, isCallComplete: false),
                .callMissing([300...902], isVoiceComplete: false),
            ])
    }

    @Test func theOtherSideIsOnlyCalledCompleteWhenItIs() throws {
        let gap: Gap = (.microphone, .unavailable, 60...180)
        let alone = RecordingNote.voiceMissing([60...180], isForLackOfMicrophone: true, isCallComplete: false)
        #expect(try notes(of: [gap], heard: []) == [alone])
        #expect(try notes(of: [gap], heard: [.microphone]) == [alone])
        #expect(try notes(of: [gap, (.system, .unavailable, 300...309)]) == [alone])
        #expect(try notes(of: [gap], stopped: .interrupted).last == alone)
        #expect(try notes(of: [gap], stopped: .lowDisk).last == alone)

        let call = RecordingNote.callMissing([600...720], isVoiceComplete: false)
        #expect(try notes(of: [gap, (.system, .unavailable, 600...720)]) == [alone, call])
        #expect(try notes(of: [(.microphone, .muted, 60...180), (.system, .unavailable, 600...720)]) == [call])
    }

    @Test func aCallNeverHeardIsSaidWithoutACause() throws {
        let notes = try notes(of: [], heard: [.microphone], callNeverHeard: true)

        #expect(notes == [.callNeverHeard])
        #expect(notes.map(said) == [localized("Nothing heard from the call: only your voice was recorded.")])
    }

    @Test func aCallNeverHeardComesAfterTheEndAndReplacesTheGapsOfTheCall() throws {
        let gaps: [Gap] = [(.microphone, .unavailable, 60...180), (.system, .unavailable, 300...420)]

        let notes = try notes(of: gaps, stopped: .interrupted, heard: [.microphone], callNeverHeard: true)

        #expect(
            notes == [
                .interrupted(at: start.addingTimeInterval(1_320)), .callNeverHeard,
                .voiceMissing([60...180], isForLackOfMicrophone: true, isCallComplete: false),
            ])
    }

    @Test func aCallWithWordsOrWithoutTheFactIsNeverSaidUnheard() throws {
        #expect(try notes(of: [], callNeverHeard: true).isEmpty)
        #expect(try notes(of: [], heard: [.microphone]).isEmpty)
        #expect(try notes(of: [], heard: [], callNeverHeard: true) == [.callNeverHeard])
    }

    @Test func aRecordingThatEndedByItselfSaysWhen() throws {
        let end = start.addingTimeInterval(1_320)
        #expect(try notes(of: [], stopped: .interrupted) == [.interrupted(at: end)])
        #expect(try notes(of: [], stopped: .lowDisk) == [.outOfSpace(at: end)])
        #expect(try notes(of: []).isEmpty)
    }
}
