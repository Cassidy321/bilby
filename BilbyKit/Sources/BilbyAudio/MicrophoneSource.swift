import BilbyCore
import Foundation

struct MicrophoneBuffer: Sendable {
    var hostTime: UInt64
    var capturedAt: HostTimeReading
    var sampleRate: Double
    var samples: [Float]
}

enum MicrophoneEvent: Sendable {
    case buffer(MicrophoneBuffer)
    case configurationChanged
}

protocol MicrophoneSource: Sendable {
    func start(delivering deliver: @escaping @Sendable (MicrophoneEvent) -> Void) async throws
    func stop() async
    func shutDown() async
}

protocol MicrophoneTimer: Sendable {
    func reading() -> HostTimeReading
    func sleep(for duration: Duration) async throws
}

struct HostMicrophoneTimer: MicrophoneTimer {
    func reading() -> HostTimeReading {
        .now()
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}
