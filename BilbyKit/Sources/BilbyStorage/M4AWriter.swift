import AVFoundation

final class M4AWriter {
    private static let longestStall: Duration = .seconds(10)

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let samplesFormat: CMAudioFormatDescription
    private let sampleRate: Double
    private var count = 0

    init(creating url: URL, format: AudioFormat, startingAt start: CMTime = .zero) throws {
        sampleRate = format.sampleRate
        samplesFormat = try CMAudioFormatDescription(
            audioStreamBasicDescription: AudioStreamBasicDescription(
                mSampleRate: format.sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
                mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0))
        writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: format.bitRate,
            ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard writer.startWriting() else { throw failure("") }
        writer.startSession(atSourceTime: start)
    }

    func append(_ samples: [Float], isolation: isolated (any Actor)? = #isolation) async throws {
        guard !samples.isEmpty else { return }
        let block = try CMBlockBuffer(length: samples.count * MemoryLayout<Float>.size)
        try samples.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        let start = CMTime(value: CMTimeValue(count), timescale: CMTimeScale(sampleRate))
        let buffer = try CMSampleBuffer(
            dataBuffer: block, formatDescription: samplesFormat, numSamples: samples.count,
            presentationTimeStamp: start, packetDescriptions: [])
        try await append(buffer)
        count += samples.count
    }

    func append(_ buffer: CMSampleBuffer, isolation: isolated (any Actor)? = #isolation) async throws {
        let waitStarted = SuspendingClock.now
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, SuspendingClock.now - waitStarted < Self.longestStall else {
                throw failure("encoder stalled")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        guard input.append(buffer) else { throw failure("") }
    }

    func finish(isolation: isolated (any Actor)? = #isolation) async throws {
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure("") }
    }

    func cancel() {
        writer.cancelWriting()
    }

    private func failure(_ reason: String) -> AudioTranscoderError {
        .unwritable(writer.error?.localizedDescription ?? reason)
    }
}
