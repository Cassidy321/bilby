import Foundation
import IOKit.pwr_mgt

protocol SleepAssertions: Sendable {
    func preventSleep() -> UInt32?
    func allowSleep(_ assertion: UInt32)
}

struct CallDevices: Sendable {
    var availableCapacity: @Sendable (URL) async throws -> Int64
    var sleep: any SleepAssertions
    var timer: any RecordingTimer
    var wallClock: @Sendable () -> Date
    var microphoneAccess: @Sendable () async -> Bool
    var microphone: @Sendable () -> any MicrophoneSource
    var tap: @Sendable () -> sending any SystemAudioSource
    var ongoingCall: @Sendable () async -> OngoingCall?
    var builtInSpeakers: @Sendable () async -> Bool
    var silenceGrace: Duration

    static let mac = CallDevices(
        availableCapacity: { try await ImportantUsage.capacity(at: $0) }, sleep: PowerAssertions(), timer: HostTimer(),
        wallClock: { Date() },
        microphoneAccess: { await MicrophoneAccess.ask() == .granted }, microphone: { EngineMicrophone() },
        tap: { ProcessTap() }, ongoingCall: { await AudioProcesses.ongoingCall() },
        builtInSpeakers: { await DefaultOutput.playsThroughBuiltInSpeakers() },
        silenceGrace: SystemTrack.silenceGrace)
}

package enum ImportantUsage {
    package static func capacity(at url: URL) async throws -> Int64 {
        var existing = url
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            existing.deleteLastPathComponent()
        }
        let values = try existing.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values.volumeAvailableCapacityForImportantUsage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: existing])
        }
        return capacity
    }
}

struct PowerAssertions: SleepAssertions {
    func preventSleep() -> UInt32? {
        var assertion = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            "PreventUserIdleSystemSleep" as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Bilby is recording a call" as CFString, &assertion)
        return result == kIOReturnSuccess ? assertion : nil
    }

    func allowSleep(_ assertion: UInt32) {
        IOPMAssertionRelease(assertion)
    }
}
