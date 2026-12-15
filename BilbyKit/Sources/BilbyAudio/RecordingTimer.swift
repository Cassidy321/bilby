import BilbyCore
import Foundation

protocol RecordingTimer: Sendable {
    func reading() -> HostTimeReading
    func sleep(for duration: Duration) async throws
}

struct HostTimer: RecordingTimer {
    func reading() -> HostTimeReading {
        .now()
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

enum Backoff {
    static let calm: TimeInterval = 1
    static let longest: TimeInterval = 10

    static func delay(afterFailures failures: Int, atMost longest: TimeInterval = longest) -> TimeInterval {
        failures == 0 ? 0 : min(longest, pow(2, Double(failures - 1)))
    }
}
