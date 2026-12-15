import AVFoundation
import Foundation

public enum AudioAnalysis {
    public static func quietestPoint(
        in source: URL,
        around time: TimeInterval,
        within radius: TimeInterval,
        step: TimeInterval = 0.1
    ) async throws -> TimeInterval {
        try await AudioWork().quietestPoint(in: source, around: time, within: radius, step: step)
    }

    public static func speechLevel(of track: URL) async throws -> Float? {
        try await AudioWork().speechLevel(of: track)
    }
}

extension AudioWork {
    func speechLevel(of track: URL) throws -> Float? {
        guard let segment = try TrackSegment(reading: track) else { return nil }
        let count = Int((segment.duration * Double(EchoRemover.sampleRate)).rounded())
        return SpeechFinder.speech(in: try levels(of: [segment], count: count))?.level
    }

    func quietestPoint(
        in source: URL, around time: TimeInterval, within radius: TimeInterval, step: TimeInterval
    ) async throws -> TimeInterval {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioTranscoderError.noAudioTrack
        }
        let total = try await asset.load(.duration).seconds
        let start = max(0, time - radius)
        let end = min(total, time + radius)
        guard end > start else { return min(max(time, 0), total) }

        let sampleRate = 16_000.0
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: end - start, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
        reader.add(output)
        guard reader.startReading() else {
            throw AudioTranscoderError.unreadable(reader.error?.localizedDescription ?? "")
        }

        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { bytes in
                if let base = bytes.baseAddress {
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
                }
            }
            samples.append(contentsOf: chunk)
        }

        let window = max(1, Int(step * sampleRate))
        var best = (energy: Float.greatestFiniteMagnitude, index: 0)
        var index = 0
        while index + window <= samples.count {
            var energy: Float = 0
            for sample in samples[index..<index + window] {
                energy += sample * sample
            }
            let distance = abs(Double(index + window / 2) / sampleRate + start - time)
            let bestDistance = abs(Double(best.index + window / 2) / sampleRate + start - time)
            if energy < best.energy || (energy == best.energy && distance < bestDistance) {
                best = (energy, index)
            }
            index += window
        }
        return start + Double(best.index + window / 2) / sampleRate
    }
}
