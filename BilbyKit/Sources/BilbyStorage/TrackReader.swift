import AVFoundation

struct TrackSegment: Hashable, Sendable {
    static let headerSize = 68

    let url: URL
    let start: TimeInterval
    let sampleRate: Double
    let frames: Int

    init?(reading url: URL, from start: TimeInterval = 0) throws {
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        guard size > Self.headerSize else { return nil }
        let file = try AVAudioFile(forReading: url)
        let format = file.fileFormat.streamDescription.pointee
        guard format.mChannelsPerFrame == 1, format.mSampleRate > 0 else {
            throw AudioTranscoderError.unreadable("Not a track: \(url.lastPathComponent)")
        }
        let announced = Int(file.length)
        let isUncompressed = format.mFormatID == kAudioFormatLinearPCM
        let written = isUncompressed ? (size - Self.headerSize) / Int(format.mBytesPerFrame) : announced
        guard Double(written - announced) < format.mSampleRate else {
            throw AudioTranscoderError.unreadable("The header of \(url.lastPathComponent) hides its sound")
        }
        frames = min(written, announced)
        guard frames > 0 else { return nil }
        self.url = url
        self.start = start
        sampleRate = format.mSampleRate
    }

    var duration: TimeInterval { Double(frames) / sampleRate }
    var end: TimeInterval { start + duration }

    func hasSound() throws -> Bool {
        let file = try AVAudioFile(forReading: url)
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(Resampler.blockSize))
        else { throw AudioTranscoderError.unreadable(url.lastPathComponent) }
        while Int(file.framePosition) < frames {
            let left = frames - Int(file.framePosition)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(left, Resampler.blockSize)))
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else {
                throw AudioTranscoderError.unreadable(url.lastPathComponent)
            }
            if UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)).contains(where: { $0 != 0 }) {
                return true
            }
        }
        return false
    }
}

final class TrackReader {
    private struct Piece {
        let segment: TrackSegment
        let origin: Int
        let range: Range<Int>
    }

    private let rate: Int
    private let pieces: [Piece]
    private var position = 0
    private var current: (piece: Int, decoder: SegmentDecoder)?

    init(_ segments: [TrackSegment], rate: Int) {
        self.rate = rate
        var end = 0
        pieces = segments.sorted { $0.start < $1.start }.compactMap { segment in
            let origin = Int((segment.start * Double(rate)).rounded())
            let last = Int((segment.end * Double(rate)).rounded())
            guard last > max(origin, end) else { return nil }
            let range = max(origin, end)..<last
            end = last
            return Piece(segment: segment, origin: origin, range: range)
        }
    }

    func samples(in range: Range<Int>) throws -> [Float] {
        if range.lowerBound != position { current = nil }
        var samples: [Float] = []
        samples.reserveCapacity(range.count)
        for (index, piece) in pieces.enumerated() where piece.range.overlaps(range) {
            let wanted = piece.range.clamped(to: range)
            samples += repeatElement(0, count: wanted.lowerBound - range.lowerBound - samples.count)
            samples += try decoder(of: index, from: wanted.lowerBound - piece.origin).samples(wanted.count)
        }
        samples += repeatElement(0, count: range.count - samples.count)
        position = range.upperBound
        return samples
    }

    private func decoder(of index: Int, from offset: Int) throws -> SegmentDecoder {
        if let current, current.piece == index { return current.decoder }
        let decoder = try SegmentDecoder(pieces[index].segment, rate: rate, from: offset)
        current = (index, decoder)
        return decoder
    }
}

private final class SegmentDecoder {
    private let resampler: Resampler

    init(_ segment: TrackSegment, rate: Int, from offset: Int) throws {
        let file = try AVAudioFile(forReading: segment.url)
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(Resampler.blockSize))
        else { throw AudioTranscoderError.unreadable(segment.url.lastPathComponent) }
        let wholeSeconds = max(0, offset / rate - 1)
        file.framePosition = AVAudioFramePosition((Double(wholeSeconds) * segment.sampleRate).rounded())
        resampler = try Resampler(from: segment.sampleRate, to: Double(rate)) {
            let left = segment.frames - Int(file.framePosition)
            guard left > 0 else { return nil }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(left, Resampler.blockSize)))
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else {
                throw AudioTranscoderError.unreadable(segment.url.lastPathComponent)
            }
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        _ = try resampler.samples(offset - wholeSeconds * rate)
    }

    func samples(_ count: Int) throws -> [Float] {
        try resampler.samples(count)
    }
}
