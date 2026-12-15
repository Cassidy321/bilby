import Foundation
import Testing

@testable import BilbyCore

struct RecordingSpaceTests {
    private let megabyte: Int64 = 1_000_000

    @Test func aRecordingNeedsTwoGigabytesToStart() {
        #expect(RecordingSpace.neededToStart == 2_000 * megabyte)
    }

    @Test(arguments: [(0.0, 200), (1_800, 305), (3_600, 410), (7_200, 620)])
    func theStopKeepsTwoHundredMegabytesAndTwoHundredTenPerHourRecorded(seconds: Double, megabytes: Int64) {
        #expect(RecordingSpace.stopsBelow(afterRecording: seconds) == megabytes * megabyte)
        #expect(RecordingSpace.warnsBelow(afterRecording: seconds) == (megabytes + 800) * megabyte)
    }

    @Test func fromTheTwoGigabyteFloorTheWarningComesAfterAnHourAndTheStopAfterTwo() {
        let perHour = Int64(RecordingSpace.bytesPerSecond * 3_600)
        let available = { (hours: Double) in RecordingSpace.neededToStart - Int64(Double(perHour) * hours) }

        #expect(available(1.10) >= RecordingSpace.warnsBelow(afterRecording: 1.10 * 3_600))
        #expect(available(1.12) < RecordingSpace.warnsBelow(afterRecording: 1.12 * 3_600))
        #expect(available(1.99) >= RecordingSpace.stopsBelow(afterRecording: 1.99 * 3_600))
        #expect(available(2.01) < RecordingSpace.stopsBelow(afterRecording: 2.01 * 3_600))
    }

    @Test func whatIsLeftCountsTheAudioAndTheReserveItGrows() {
        let left = RecordingSpace.recordingLeft(available: 940 * megabyte, afterRecording: 0)

        #expect(abs(left / 60 - 49.3) < 0.1)
        #expect(RecordingSpace.recordingLeft(available: 150 * megabyte, afterRecording: 0) == 0)
    }

    @Test func aWarningLeavesAboutAnHourOfRecording() {
        let available = RecordingSpace.warnsBelow(afterRecording: 3_600)

        #expect(abs(RecordingSpace.recordingLeft(available: available, afterRecording: 3_600) / 60 - 53.3) < 0.1)
    }
}
