import AVFoundation
import Foundation

public enum TestAudio {
    public static func tonesWithSilence(
        at url: URL,
        parts: [(seconds: Double, loud: Bool)],
        sampleRate: Double = 44_100,
        channels: AVAudioChannelCount = 2
    ) throws {
        let format = try require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for part in parts {
            let frames = AVAudioFrameCount(part.seconds * sampleRate)
            let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0..<Int(channels) {
                let data = try require(buffer.floatChannelData?[channel])
                for frame in 0..<Int(frames) {
                    data[frame] = part.loud ? 0.5 * Float(sin(2 * Double.pi * 440 * Double(frame) / sampleRate)) : 0
                }
            }
            try file.write(from: buffer)
        }
    }

    public static func temporaryURL(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bilby-audio-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }
}

private struct MissingValue: Error {}

private func require<T>(_ value: T?) throws -> T {
    guard let value else { throw MissingValue() }
    return value
}
