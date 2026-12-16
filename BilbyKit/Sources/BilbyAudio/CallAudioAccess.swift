import Dispatch
import os

public enum CallAudioAccess {
    private static let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "system-audio")
    private static let queue = DispatchQueue(
        label: "io.github.cassidy321.bilby.call-audio-access", qos: .userInitiated)

    public static func ask() async {
        await ask(devices: .mac)
    }

    static func ask(devices: CallDevices) async {
        _ = await devices.microphoneAccess()
        await queue.run { openAndClose(devices.tap()) }
    }

    private static func openAndClose(_ tap: any SystemAudioSource) {
        defer { tap.stop() }
        do {
            let format = try tap.open()
            try tap.start(
                filling: AudioRing(
                    seconds: 1, sampleRate: format.sampleRate, channels: format.channels,
                    firstBuffer: format.firstTapBuffer))
        } catch {
            logger.error("Call audio did not open: \(logDescription(of: error), privacy: .public)")
        }
    }
}
