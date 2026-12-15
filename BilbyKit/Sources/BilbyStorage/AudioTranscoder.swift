import AVFoundation
import Foundation

public struct AudioFormat: Hashable, Sendable {
    public var sampleRate: Double
    public var bitRate: Int

    public static let playback = AudioFormat(sampleRate: 44_100, bitRate: 64_000)
    public static let upload = AudioFormat(sampleRate: 16_000, bitRate: 32_000)
}

public enum AudioTranscoderError: Error, Equatable {
    case noAudioTrack
    case unreadable(String)
    case unwritable(String)
}

public typealias AudioConversion =
    @Sendable (
        _ source: URL, _ destination: URL, _ format: AudioFormat, _ range: ClosedRange<TimeInterval>?,
        _ progress: @Sendable (Double) -> Void
    ) async throws -> TimeInterval

public enum AudioTranscoder {
    public static func duration(of source: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: source)
        guard try await asset.loadTracks(withMediaType: .audio).first != nil else {
            throw AudioTranscoderError.noAudioTrack
        }
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else { throw AudioTranscoderError.unreadable("No duration") }
        return seconds
    }

    public static func partialURL(for destination: URL) -> URL {
        destination.deletingPathExtension().appendingPathExtension("partial.m4a")
    }

    public static func transcode(
        _ source: URL,
        to destination: URL,
        format: AudioFormat,
        range: ClosedRange<TimeInterval>? = nil,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> TimeInterval {
        try await AudioWork().transcode(source, to: destination, format: format, range: range, progress: progress)
    }
}

actor AudioWork {
    private let queue = DispatchSerialQueue(label: "io.github.cassidy321.bilby.audio", qos: .utility)

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    func transcode(
        _ source: URL,
        to destination: URL,
        format: AudioFormat,
        range: ClosedRange<TimeInterval>?,
        progress: @Sendable (Double) -> Void
    ) async throws -> TimeInterval {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioTranscoderError.noAudioTrack
        }
        let total = try await asset.load(.duration).seconds
        let lower = max(0, range?.lowerBound ?? 0)
        let upper = min(total, range?.upperBound ?? total)
        guard total.isFinite, lower.isFinite, upper.isFinite, upper > lower else {
            throw AudioTranscoderError.unreadable("No audio between \(lower) and \(upper) s")
        }
        let window = lower...upper
        let length = upper - lower

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: window.lowerBound, preferredTimescale: 600),
            duration: CMTime(seconds: length, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
        reader.add(output)

        let partial = AudioTranscoder.partialURL(for: destination)
        try? FileManager.default.removeItem(at: partial)
        defer { try? FileManager.default.removeItem(at: partial) }
        let writer = try AVAssetWriter(outputURL: partial, fileType: .m4a)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: format.bitRate,
            ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)

        guard reader.startReading() else {
            throw AudioTranscoderError.unreadable(reader.error?.localizedDescription ?? "")
        }
        guard writer.startWriting() else {
            throw AudioTranscoderError.unwritable(writer.error?.localizedDescription ?? "")
        }
        writer.startSession(atSourceTime: reader.timeRange.start)

        var lastReported = -1.0
        do {
            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let waitStarted = ContinuousClock.now
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing, ContinuousClock.now - waitStarted < .seconds(10) else {
                        throw AudioTranscoderError.unwritable(writer.error?.localizedDescription ?? "encoder stalled")
                    }
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard input.append(buffer) else {
                    throw AudioTranscoderError.unwritable(writer.error?.localizedDescription ?? "")
                }
                let done = (buffer.presentationTimeStamp.seconds - window.lowerBound) / max(length, 0.001)
                if done - lastReported >= 0.01 {
                    lastReported = done
                    progress(min(done, 1))
                }
            }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw AudioTranscoderError.unreadable(reader.error?.localizedDescription ?? "")
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw AudioTranscoderError.unwritable(writer.error?.localizedDescription ?? "")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: destination)
        }
        progress(1)
        return length
    }
}
