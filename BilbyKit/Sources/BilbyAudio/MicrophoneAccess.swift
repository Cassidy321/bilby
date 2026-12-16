import AVFoundation

public enum MicrophoneAccess: Hashable, Sendable {
    case notAsked
    case granted
    case denied

    public static func current() async -> MicrophoneAccess {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    public static func ask() async -> MicrophoneAccess {
        let current = await current()
        guard current == .notAsked else { return current }
        return await AVCaptureDevice.requestAccess(for: .audio) ? .granted : .denied
    }
}
