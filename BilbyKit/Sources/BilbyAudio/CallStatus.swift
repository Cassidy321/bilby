import BilbyCore
import Foundation

public struct CallStatus: Hashable, Sendable {
    public enum Phase: Hashable, Sendable {
        case recording
        case paused(since: TimeInterval)
        case stopped(Recording.StopReason)
    }

    public var meeting: UUID
    public var phase: Phase
    public var duration: TimeInterval
    public var bytesWritten: Int64
    public var availableCapacity: Int64?
    public var microphone: MicrophoneState
    public var microphoneLevel: Float?
    public var callLevel: Float?
    public var alerts: [CallAlert]
}

public enum CallAlert: Hashable, Sendable {
    case heardNothingFromTheCall
    case microphoneChanged(at: TimeInterval, interruption: TimeInterval)
    case microphoneLost(since: TimeInterval)
    case builtInSpeakers
    case lowDisk(available: Int64, recordingLeft: TimeInterval)
}
