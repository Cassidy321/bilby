import Foundation
import Testing

@testable import BilbyCore

struct RecordingSpaceTests {
    private let megabyte: Int64 = 1_000_000

    @Test func aRecordingNeedsTwoGigabytesToStart() {
        #expect(RecordingSpace.neededToStart == 2_000 * megabyte)
    }

    @Test(arguments: [(0.0, 200), (1_800, 260), (3_600, 320), (7_200, 440)])
    func theStopKeepsTwoHundredMegabytesAndAHundredTwentyPerHourRecorded(seconds: Double, megabytes: Int64) {
        #expect(RecordingSpace.stopsBelow(afterRecording: seconds) == megabytes * megabyte)
        #expect(RecordingSpace.warnsBelow(afterRecording: seconds) == (megabytes + 800) * megabyte)
    }

    @Test func fromTheTwoGigabyteFloorTheWarningComesAfterAnHourAndTheStopAfterTwo() {
        let perHour = Int64(RecordingSpace.bytesPerSecond * 3_600)
        let available = { (hours: Double) in RecordingSpace.neededToStart - Int64(Double(perHour) * hours) }

        #expect(available(1.22) >= RecordingSpace.warnsBelow(afterRecording: 1.22 * 3_600))
        #expect(available(1.24) < RecordingSpace.warnsBelow(afterRecording: 1.24 * 3_600))
        #expect(available(2.21) >= RecordingSpace.stopsBelow(afterRecording: 2.21 * 3_600))
        #expect(available(2.23) < RecordingSpace.stopsBelow(afterRecording: 2.23 * 3_600))
    }

    @Test func whatIsLeftCountsTheAudioAndTheReserveItGrows() {
        let left = RecordingSpace.recordingLeft(available: 940 * megabyte, afterRecording: 0)

        #expect(abs(left / 60 - 54.7) < 0.1)
        #expect(RecordingSpace.recordingLeft(available: 150 * megabyte, afterRecording: 0) == 0)
    }

    @Test func aWarningLeavesAboutAnHourOfRecording() {
        let available = RecordingSpace.warnsBelow(afterRecording: 3_600)

        #expect(abs(RecordingSpace.recordingLeft(available: available, afterRecording: 3_600) / 60 - 59.2) < 0.1)
    }
}
