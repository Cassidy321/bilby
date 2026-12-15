import AVFoundation

final class Resampler {
    typealias Read = () throws -> [Float]?

    static let blockSize = 32_768

    private let read: Read
    private let conversion: Conversion?
    private var pending: [Float] = []
    private var hasEnded = false

    init(from source: Double, to target: Double, read: @escaping Read) throws {
        self.read = read
        conversion = source == target ? nil : try Conversion(from: source, to: target)
    }

    func samples(_ count: Int) throws -> [Float] {
        while pending.count < count, !hasEnded {
            let block = try read()
            hasEnded = block == nil
            pending += try conversion?.convert(block) ?? block ?? []
        }
        let known = min(count, pending.count)
        let samples = pending[..<known] + [Float](repeating: 0, count: count - known)
        pending.removeFirst(known)
        return Array(samples)
    }
}

private final class Conversion {
    private let converter: AVAudioConverter
    private let input: AVAudioPCMBuffer
    private let output: AVAudioPCMBuffer

    init(from source: Double, to target: Double) throws {
        guard let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: source, channels: 1),
            let targetFormat = AVAudioFormat(standardFormatWithSampleRate: target, channels: 1),
            let converter = AVAudioConverter(from: sourceFormat, to: targetFormat),
            let input = AVAudioPCMBuffer(
                pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(Resampler.blockSize)),
            let output = AVAudioPCMBuffer(
                pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(Resampler.blockSize))
        else { throw AudioTranscoderError.unreadable("No conversion from \(source) to \(target) Hz") }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        self.converter = converter
        self.input = input
        self.output = output
    }

    func convert(_ block: [Float]?) throws -> [Float] {
        var waiting = block.flatMap(fill)
        var converted: [Float] = []
        while true {
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, status in
                defer { waiting = nil }
                status.pointee = waiting != nil ? .haveData : block == nil ? .endOfStream : .noDataNow
                return waiting
            }
            guard status != .error, let channel = output.floatChannelData?[0] else {
                throw AudioTranscoderError.unreadable(failure?.localizedDescription ?? "")
            }
            converted += UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
            if status != .haveData { return converted }
        }
    }

    private func fill(_ block: [Float]) -> AVAudioPCMBuffer? {
        precondition(block.count <= Resampler.blockSize)
        guard !block.isEmpty, let channel = input.floatChannelData?[0] else { return nil }
        block.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: block.count) }
        }
        input.frameLength = AVAudioFrameCount(block.count)
        return input
    }
}
