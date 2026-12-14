import Foundation

public enum RecordingSpace {
    public static let neededToStart: Int64 = 2_000_000_000
    public static let reserve: Int64 = 200_000_000
    public static let reservePerHour: Int64 = 120_000_000
    public static let warningMargin: Int64 = 800_000_000
    public static let bytesPerSecond: Double = 2 * 48_000 * 2

    public static func stopsBelow(afterRecording seconds: TimeInterval) -> Int64 {
        reserve + Int64((Double(reservePerHour) * max(0, seconds) / 3_600).rounded())
    }

    public static func warnsBelow(afterRecording seconds: TimeInterval) -> Int64 {
        stopsBelow(afterRecording: seconds) + warningMargin
    }

    public static func recordingLeft(available: Int64, afterRecording seconds: TimeInterval) -> TimeInterval {
        let spare = Double(available - stopsBelow(afterRecording: seconds))
        return max(0, spare / (bytesPerSecond + Double(reservePerHour) / 3_600))
    }
}
