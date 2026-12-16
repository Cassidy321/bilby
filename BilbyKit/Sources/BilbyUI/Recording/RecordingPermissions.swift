import BilbyAudio
import Foundation
import Observation

struct RecordingAccess: Sendable {
    var microphone: @Sendable () async -> MicrophoneAccess
    var askForTheMicrophone: @Sendable () async -> MicrophoneAccess
    var askForTheCallAudio: @Sendable () async -> Void

    static let mac = RecordingAccess(
        microphone: { await MicrophoneAccess.current() },
        askForTheMicrophone: { await MicrophoneAccess.ask() },
        askForTheCallAudio: { await CallAudioAccess.ask() })
}

@MainActor
@Observable
final class RecordingPermissions {
    enum Question {
        case microphone
        case callAudio
    }

    static let callAudioAskedKey = "callAudioAsked"

    private(set) var microphone: MicrophoneAccess?
    private(set) var hasAskedForCallAudio: Bool
    private(set) var waitingFor: Question?
    private let access: RecordingAccess
    private let defaults: UserDefaults

    init(access: RecordingAccess = .mac, defaults: UserDefaults = .standard) {
        self.access = access
        self.defaults = defaults
        hasAskedForCallAudio = defaults.bool(forKey: Self.callAudioAskedKey)
    }

    func refresh() async {
        let current = await access.microphone()
        if waitingFor != .microphone { microphone = current }
    }

    func microphoneWasRefused() {
        microphone = .denied
    }

    func askForTheMicrophone() async {
        guard waitingFor == nil, microphone != .granted else { return }
        waitingFor = .microphone
        microphone = await access.askForTheMicrophone()
        waitingFor = nil
    }

    func askForTheCallAudio() async {
        if microphone != .granted { await askForTheMicrophone() }
        guard waitingFor == nil else { return }
        waitingFor = .callAudio
        await access.askForTheCallAudio()
        waitingFor = nil
        callAudioWasAsked()
    }

    func callAudioWasAsked() {
        hasAskedForCallAudio = true
        defaults.set(true, forKey: Self.callAudioAskedKey)
    }
}
