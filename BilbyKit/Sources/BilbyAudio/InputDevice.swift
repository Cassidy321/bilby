import CoreAudio

enum InputDevice {
    static func defaultName() -> String? {
        guard
            let device = try? HALProperty.read(
                kAudioHardwarePropertyDefaultInputDevice, of: HALProperty.system,
                initial: AudioObjectID(kAudioObjectUnknown)), device != kAudioObjectUnknown
        else { return nil }
        return try? HALProperty.string(kAudioObjectPropertyName, of: device)
    }
}
