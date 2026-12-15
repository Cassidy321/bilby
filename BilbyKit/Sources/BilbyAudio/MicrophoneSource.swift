import BilbyCore
import Foundation

struct MicrophoneBuffer: Sendable {
    var hostTime: UInt64
    var capturedAt: HostTimeReading
    var sampleRate: Double
    var samples: [Float]
}

enum MicrophoneEvent: Sendable {
    case opened(microphone: String?)
    case buffer(MicrophoneBuffer)
    case configurationChanged
}

protocol MicrophoneSource: Sendable {
    func start(delivering deliver: @escaping @Sendable (MicrophoneEvent) -> Void) async throws
    func stop() async
    func shutDown() async
}
