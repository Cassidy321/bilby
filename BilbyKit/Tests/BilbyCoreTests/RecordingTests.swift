import Foundation
import Testing

@testable import BilbyCore

struct RecordingTests {
    private let startedAt = Date(timeIntervalSince1970: 1_797_244_927)

    @Test func readsTheRecordingOfTheADR() throws {
        let json = """
            {
              "formatVersion": 1,
              "startedAt": "2026-12-14T10:42:07Z",
              "stopReason": "user",
              "segments": [
                { "track": "microphone", "file": "microphone-1.caf", "start": 0.0 },
                { "track": "system", "file": "system-1.caf", "start": 0.42 },
                { "track": "microphone", "file": "microphone-2.caf", "start": 980.6 }
              ],
              "gaps": [
                { "track": "microphone", "start": 541.3, "end": 980.6, "reason": "unavailable" }
              ]
            }
            """
        let recording = try BilbyJSON.decoder().decode(Recording.self, from: Data(json.utf8))

        #expect(recording.startedAt == startedAt)
        #expect(recording.stopReason == .user)
        #expect(recording.segments.map(\.file) == ["microphone-1.caf", "system-1.caf", "microphone-2.caf"])
        #expect(recording.segments.map(\.start) == [0, 0.42, 980.6])
        #expect(recording.gaps.first?.reason == .unavailable)
        #expect(recording.gaps.first?.end == 980.6)
        #expect(
            try BilbyJSON.decoder().decode(Recording.self, from: BilbyJSON.encoder().encode(recording)) == recording)
    }

    @Test func aCallNeverHeardIsWrittenOnlyWhenItIsTrue() throws {
        var recording = Recording(startedAt: startedAt)
        let quiet = try #require(String(data: BilbyJSON.encoder().encode(recording), encoding: .utf8))
        #expect(!quiet.contains("heardNothingFromTheCall"))

        recording.heardNothingFromTheCall = true
        let data = try BilbyJSON.encoder().encode(recording)

        #expect(String(data: data, encoding: .utf8)?.contains(#""heardNothingFromTheCall" : true"#) == true)
        #expect(try BilbyJSON.decoder().decode(Recording.self, from: data).heardNothingFromTheCall)
    }

    @Test func aRecordingWrittenBeforeTheFieldWasHeard() throws {
        let json =
            #"{"formatVersion":1,"startedAt":"2026-12-14T10:42:07Z","stopReason":"user","segments":[],"gaps":[]}"#

        let recording = try BilbyJSON.decoder().decode(Recording.self, from: Data(json.utf8))

        #expect(!recording.heardNothingFromTheCall)
        #expect(recording.stopReason == .user)
    }

    @Test func aRecordingInProgressHasNoStopReasonAndItsOpenGapNoEnd() throws {
        var recording = Recording(startedAt: startedAt)
        _ = try recording.openSegment(.microphone, at: 0)
        try recording.openGap(.microphone, .muted, at: 12.5)

        let json = try #require(String(data: BilbyJSON.encoder().encode(recording), encoding: .utf8))

        #expect(json.contains(#""formatVersion" : 1"#))
        #expect(json.contains(#""startedAt" : "2026-12-14T10:42:07Z""#))
        #expect(json.contains(#""reason" : "muted""#))
        #expect(!json.contains("stopReason"))
        #expect(!json.contains("\"end\""))
    }

    @Test func eachSegmentIsNamedAfterItsTrackAndRank() throws {
        var recording = Recording(startedAt: startedAt)

        let files = try [
            recording.openSegment(.microphone, at: 0),
            recording.openSegment(.system, at: 0.42),
            recording.openSegment(.microphone, at: 980.6),
            recording.openSegment(.microphone, at: 1200),
        ]
        .map(\.file)

        #expect(files == ["microphone-1.caf", "system-1.caf", "microphone-2.caf", "microphone-3.caf"])
        #expect(recording.segments.map(\.file) == files)
    }

    @Test func aSegmentOpenedFromTheFileOnDiskContinuesTheNumbering() throws {
        var recording = Recording(startedAt: startedAt)
        _ = try recording.openSegment(.system, at: 0)
        var reread = try BilbyJSON.decoder().decode(Recording.self, from: BilbyJSON.encoder().encode(recording))

        #expect(try reread.openSegment(.system, at: 60).file == "system-2.caf")
    }

    @Test func aGapOpensThenCloses() throws {
        var recording = Recording(startedAt: startedAt)
        try recording.openGap(.microphone, .unavailable, at: 541.3)
        #expect(recording.gaps.map(\.isOpen) == [true])

        recording.closeGap(.microphone, at: 980.6)

        #expect(recording.gaps.map(\.end) == [980.6])
    }

    @Test func theTrackComingBackClosesItsGapWhereTheNewSegmentStarts() throws {
        var recording = Recording(startedAt: startedAt)
        _ = try recording.openSegment(.microphone, at: 0)
        try recording.openGap(.microphone, .unavailable, at: 541.3)
        try recording.openGap(.system, .paused, at: 600)

        _ = try recording.openSegment(.microphone, at: 980.6)

        #expect(recording.gaps.map(\.end) == [980.6, nil])
    }

    @Test(arguments: [(10.0, 10.1, false), (10.0, 9.9, false), (10.0, 10.11, true), (10.0, 9.8, true)])
    func buffersJumpWhenTheyLandMoreThanATenthOfASecondFromWhereTheTrackEnds(
        end: Double, start: Double, jumps: Bool
    ) {
        #expect(Recording.jumps(from: end, to: start) == jumps)
    }

    @Test func aJumpForwardLeavesAClosedGapBetweenTheTwoSegments() throws {
        var recording = Recording(startedAt: startedAt)
        _ = try recording.openSegment(.microphone, at: 0)

        let next = try recording.openSegment(.microphone, at: 3_660, after: 60)

        #expect(next.file == "microphone-2.caf")
        #expect(next.start == 3_660)
        #expect(recording.gaps.map(\.track) == [.microphone])
        #expect(recording.gaps.map(\.reason) == [.unavailable])
        #expect(recording.gaps.map(\.start) == [60])
        #expect(recording.gaps.map(\.end) == [3_660])
    }

    @Test func aSegmentThatContinuesOrGoesBackLeavesNoGap() throws {
        var recording = Recording(startedAt: startedAt)
        _ = try recording.openSegment(.system, at: 0)

        _ = try recording.openSegment(.system, at: 60.05, after: 60)
        _ = try recording.openSegment(.system, at: 90, after: 120)

        #expect(recording.segments.map(\.file) == ["system-1.caf", "system-2.caf", "system-3.caf"])
        #expect(recording.gaps.isEmpty)
    }

    @Test func aPauseLeavesAClosedPausedGapOnEveryTrackAndClosesWhatWasOpen() throws {
        var recording = Recording(startedAt: startedAt)
        _ = try recording.openSegment(.microphone, at: 0)
        try recording.openGap(.system, .unavailable, at: 30)

        try recording.pause(from: 60, to: 70)

        #expect(recording.gaps.map(\.track) == [.system, .microphone, .system])
        #expect(recording.gaps.map(\.reason) == [.unavailable, .paused, .paused])
        #expect(recording.gaps.map(\.start) == [30, 60, 60])
        #expect(recording.gaps.map(\.end) == [60, 70, 70])
        #expect(throws: RecordingError.stopped) {
            var stopped = recording
            stopped.stop(.user, at: 80)
            try stopped.pause(from: 90, to: 95)
        }
    }

    @Test func aTrackHasOneOpenGapAtATimeAndKeepsItsFirstReason() throws {
        var recording = Recording(startedAt: startedAt)
        try recording.openGap(.microphone, .unavailable, at: 10)
        try recording.openGap(.microphone, .muted, at: 20)

        #expect(recording.gaps.count == 1)
        #expect(recording.gaps.first?.reason == .unavailable)
        #expect(recording.gaps.first?.start == 10)
    }

    @Test func stoppingClosesEveryOpenGapAndLeavesClosedOnesAlone() throws {
        var recording = Recording(startedAt: startedAt)
        try recording.openGap(.microphone, .unavailable, at: 10)
        recording.closeGap(.microphone, at: 20)
        try recording.openGap(.microphone, .muted, at: 30)
        try recording.openGap(.system, .paused, at: 40)

        recording.stop(.user, at: 50)

        #expect(recording.gaps.map(\.end) == [20, 50, 50])
        #expect(recording.stopReason == .user)
    }

    @Test func aStopReasonAlreadyWrittenIsKept() throws {
        var recording = Recording(startedAt: startedAt)
        recording.stop(.lowDisk, at: 50)

        recording.stop(.interrupted, at: 60)

        #expect(recording.stopReason == .lowDisk)
    }

    @Test func aStopFoundWithAGapStillOpenClosesItAndKeepsItsReason() throws {
        let json = """
            {"formatVersion":1,"startedAt":"2026-12-14T10:42:07Z","stopReason":"user","segments":[],
             "gaps":[{"track":"microphone","start":5,"reason":"unavailable"}]}
            """
        var recording = try BilbyJSON.decoder().decode(Recording.self, from: Data(json.utf8))

        recording.stop(.interrupted, at: 42)

        #expect(recording.stopReason == .user)
        #expect(recording.gaps.first?.end == 42)
    }

    @Test func nothingOpensOnceStopped() throws {
        var recording = Recording(startedAt: startedAt)
        recording.stop(.user, at: 10)

        #expect(throws: RecordingError.stopped) { try recording.openSegment(.microphone, at: 11) }
        #expect(throws: RecordingError.stopped) { try recording.openGap(.system, .paused, at: 11) }
        #expect(recording.segments.isEmpty)
        #expect(recording.gaps.isEmpty)
    }

    @Test func aGapNeverEndsBeforeItStarts() throws {
        var recording = Recording(startedAt: startedAt)
        try recording.openGap(.microphone, .unavailable, at: 30)
        try recording.openGap(.system, .unavailable, at: 30)

        recording.closeGap(.microphone, at: 29.9)
        recording.stop(.interrupted, at: 12)

        #expect(recording.gaps.map(\.end) == [30, 30])
    }

    @Test func aNewerFormatIsReadOnly() throws {
        let json = """
            {"formatVersion":2,"startedAt":"2026-12-14T10:42:07Z","segments":[],"gaps":[],"somethingNew":true}
            """
        let recording = try BilbyJSON.decoder().decode(Recording.self, from: Data(json.utf8))

        #expect(recording.isReadOnly)
        #expect(!Recording(startedAt: startedAt).isReadOnly)
    }

    @Test func writingAlwaysStampsTheCurrentVersion() throws {
        let older = #"{"formatVersion":0,"startedAt":"2026-12-14T10:42:07Z","segments":[],"gaps":[]}"#
        let recording = try BilbyJSON.decoder().decode(Recording.self, from: Data(older.utf8))
        let written = try JSONSerialization.jsonObject(with: BilbyJSON.encoder().encode(recording)) as? [String: Any]

        #expect(written?["formatVersion"] as? Int == Recording.currentFormatVersion)
    }

    @Test(arguments: ["../meeting.json", "/Users/someone/voice.caf", "", ".", "..", ".hidden.caf", "a/b.caf"])
    func aSegmentFileNeverLeavesTheMeetingFolder(file: String) throws {
        let json = """
            {"formatVersion":1,"startedAt":"2026-12-14T10:42:07Z","gaps":[],
             "segments":[{"track":"microphone","file":"\(file)","start":0}]}
            """

        #expect(throws: DecodingError.self) {
            try BilbyJSON.decoder().decode(Recording.self, from: Data(json.utf8))
        }
    }

    @Test func startsOnAWholeSecondLikeEveryDateOfTheFolder() {
        let recording = Recording(startedAt: Date(timeIntervalSince1970: 1_797_244_927.82))

        #expect(recording.startedAt == startedAt)
    }

    @Test func itsMeetingIsRecordedAndCreatedWhenTheRecordingStarted() {
        let meeting = Meeting.recorded(Recording(startedAt: startedAt), title: "Appel")

        #expect(meeting.origin == Origin(kind: .recorded))
        #expect(meeting.createdAt == startedAt)
        #expect(meeting.transcription.state == .none)
        #expect(meeting.duration == 0)
    }
}

struct RecordingClockTests {
    private let appleSilicon = Timebase(numer: 125, denom: 3)
    private let intel = Timebase(numer: 1, denom: 1)
    private let ticksPerSecond: UInt64 = 24_000_000
    private let tenDaysUp: UInt64 = 10 * 86_400 * 24_000_000
    private let onTheSecond = Date(timeIntervalSince1970: 1_797_244_927)

    @Test func aBufferIsPlacedFromTheClickOnRecord() {
        let click = HostTimeReading(absolute: tenDaysUp, continuous: tenDaysUp + 7 * ticksPerSecond)
        let clock = RecordingClock(clickedAt: onTheSecond, reading: click, timebase: appleSilicon)
        let hostTime = tenDaysUp + 3 * ticksPerSecond / 2
        let arrival = HostTimeReading(absolute: hostTime + 240_000, continuous: hostTime + 240_000 + 7 * ticksPerSecond)

        #expect(clock.seconds(atHostTime: hostTime, readAt: arrival) == 1.5)
    }

    @Test func timesCountFromTheWholeSecondThatStartedAtRecords() {
        let click = HostTimeReading(absolute: tenDaysUp, continuous: tenDaysUp)
        let clock = RecordingClock(
            clickedAt: onTheSecond.addingTimeInterval(0.75), reading: click, timebase: appleSilicon)

        #expect(clock.startedAt == onTheSecond)
        #expect(Recording(startedAt: clock.startedAt).startedAt == clock.startedAt)
        #expect(clock.seconds(atHostTime: tenDaysUp, readAt: click) == 0.75)
        #expect(clock.seconds(atHostTime: tenDaysUp + ticksPerSecond, readAt: click) == 1.75)
    }

    @Test func aSleepDuringTheRecordingShowsAsTimeThatPassed() {
        let slept: UInt64 = 3_600 * ticksPerSecond
        let click = HostTimeReading(absolute: tenDaysUp, continuous: tenDaysUp)
        let clock = RecordingClock(clickedAt: onTheSecond, reading: click, timebase: appleSilicon)
        let hostTime = tenDaysUp + 60 * ticksPerSecond
        let afterWaking = HostTimeReading(absolute: hostTime, continuous: hostTime + slept)

        #expect(clock.seconds(atHostTime: hostTime, readAt: afterWaking) == 3_660)
    }

    @Test func aBufferReadBeforeTheSleepKeepsItsPlaceEvenIfConvertedAfter() {
        let click = HostTimeReading(absolute: tenDaysUp, continuous: tenDaysUp)
        let clock = RecordingClock(clickedAt: onTheSecond, reading: click, timebase: appleSilicon)
        let hostTime = tenDaysUp + 60 * ticksPerSecond
        let atCapture = HostTimeReading(absolute: hostTime, continuous: hostTime)

        #expect(clock.seconds(atHostTime: hostTime, readAt: atCapture) == 60)
    }

    @Test func aBufferThatStartedBeforeTheClickIsPlacedBeforeZero() {
        let click = HostTimeReading(absolute: tenDaysUp, continuous: tenDaysUp)
        let clock = RecordingClock(clickedAt: onTheSecond, reading: click, timebase: appleSilicon)
        let hostTime = tenDaysUp - ticksPerSecond / 100

        #expect(clock.seconds(atHostTime: hostTime, readAt: click) == -0.01)
    }

    @Test func intelTicksAreNanoseconds() {
        let click = HostTimeReading(absolute: 5_000_000_000, continuous: 9_000_000_000)
        let clock = RecordingClock(clickedAt: onTheSecond.addingTimeInterval(0.5), reading: click, timebase: intel)
        let later = HostTimeReading(absolute: 7_500_000_000, continuous: 11_500_000_000)

        #expect(clock.seconds(atHostTime: 7_250_000_000, readAt: later) == 2.75)
    }

    @Test func theHostClockAdvancesWithTheMachClocks() {
        let clock = RecordingClock(clickedAt: .now, reading: .now())
        let now = HostTimeReading.now()

        let seconds = clock.seconds(atHostTime: now.absolute, readAt: now)

        #expect(seconds >= 0)
        #expect(seconds < 2)
    }
}
