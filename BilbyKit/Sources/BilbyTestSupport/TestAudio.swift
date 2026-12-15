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
        let tone = try oneSecond(of: format) { 0.5 * Float(sin(2 * Double.pi * 440 * Double($0) / sampleRate)) }
        let silence = try oneSecond(of: format) { _ in 0 }
        for part in parts {
            let second = part.loud ? tone : silence
            var remaining = AVAudioFrameCount(part.seconds * sampleRate)
            while remaining > 0 {
                second.frameLength = min(remaining, second.frameCapacity)
                try file.write(from: second)
                remaining -= second.frameLength
            }
        }
    }

    private static func oneSecond(of format: AVAudioFormat, _ sample: (Int) -> Float) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(format.sampleRate)
        let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let channels = try require(buffer.floatChannelData)
        for frame in 0..<Int(frames) {
            let value = sample(frame)
            for channel in 0..<Int(format.channelCount) { channels[channel][frame] = value }
        }
        return buffer
    }

    public static func temporaryURL(_ name: String) -> URL {
        let folder = Scratch.folder.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }
}

private struct MissingValue: Error {}

private func require<T>(_ value: T?) throws -> T {
    guard let value else { throw MissingValue() }
    return value
}
