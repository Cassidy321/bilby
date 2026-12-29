import CoreAudio
import Foundation
import os

package enum InputDevice: Hashable, Sendable {
    case missing
    case connected(name: String?)

    private static let queue = DispatchQueue(label: "io.github.cassidy321.bilby.input", qos: .userInitiated)
    private static let followers = OSAllocatedUnfairLock(
        initialState: [UUID: AsyncStream<InputDevice>.Continuation]())
    private static let isListening: Bool = {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let changed: AudioObjectPropertyListenerProc = { _, _, _, _ in
            queue.async { publish() }
            return kAudioHardwareNoError
        }
        return AudioObjectAddPropertyListener(HALProperty.system, &address, changed, nil) == kAudioHardwareNoError
    }()

    static func defaultName() -> String? {
        if case .connected(let name) = current() { name } else { nil }
    }

    package static func changes() -> AsyncStream<InputDevice> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { follower in
            let id = UUID()
            followers.withLock { $0[id] = follower }
            follower.onTermination = { _ in followers.withLock { $0[id] = nil } }
            queue.async {
                _ = isListening
                publish()
            }
        }
    }

    private static func publish() {
        let device = current()
        for follower in followers.withLock({ Array($0.values) }) { follower.yield(device) }
    }

    private static func current() -> InputDevice {
        guard
            let device = try? HALProperty.read(
                kAudioHardwarePropertyDefaultInputDevice, of: HALProperty.system,
                initial: AudioObjectID(kAudioObjectUnknown)), device != kAudioObjectUnknown
        else { return .missing }
        return .connected(name: try? HALProperty.string(kAudioObjectPropertyName, of: device))
    }
}
