import CoreAudio
import IOKit.audio

public enum DefaultOutput {
    public static func isBuiltInSpeakers() throws -> Bool {
        let device = try HALProperty.defaultOutputDevice()
        guard device != kAudioObjectUnknown else { return false }
        let transport: UInt32 = try HALProperty.read(kAudioDevicePropertyTransportType, of: device, initial: 0)
        let dataSource: UInt32? = try? HALProperty.read(
            kAudioDevicePropertyDataSource, of: device, scope: kAudioObjectPropertyScopeOutput, initial: 0)
        return isBuiltInSpeakers(transport: transport, dataSource: dataSource)
    }

    static func isBuiltInSpeakers(transport: UInt32, dataSource: UInt32?) -> Bool {
        transport == kAudioDeviceTransportTypeBuiltIn
            && dataSource == UInt32(kIOAudioOutputPortSubTypeInternalSpeaker)
    }
}
