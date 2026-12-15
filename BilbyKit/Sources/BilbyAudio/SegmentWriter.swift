import BilbyStorage
import Darwin
import Foundation

public enum SegmentWriterError: Error, Equatable {
    case invalidSampleRate
    case closed
}

public final class SegmentWriter {
    private static let flushInterval: TimeInterval = 10

    public let sampleRate: Double
    public private(set) var frames: Int64 = 0
    public private(set) var framesOnDrive: Int64 = 0
    private var descriptor: Int32
    private var converted: [Int16] = []

    public init(creating url: URL, sampleRate: Double) throws {
        guard sampleRate.isFinite, sampleRate > 0 else { throw SegmentWriterError.invalidSampleRate }
        let descriptor = try DurableFile.open(url, flags: O_WRONLY | O_CREAT | O_EXCL)
        do {
            try CAFHeader.bytes(sampleRate: sampleRate).withUnsafeBytes { header in
                try DurableFile.write(header, to: descriptor, at: 0)
            }
            try DurableFile.flushToDrive(descriptor)
            try DurableFile.flushToDrive(folder: url.deletingLastPathComponent())
        } catch {
            Darwin.close(descriptor)
            unlink(url.path)
            throw error
        }
        self.sampleRate = sampleRate
        self.descriptor = descriptor
    }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    public func append(_ interleaved: UnsafeBufferPointer<Float>, channels: Int) throws {
        guard descriptor >= 0 else { throw SegmentWriterError.closed }
        guard channels > 0, interleaved.count >= channels else { return }
        let count = interleaved.count / channels
        converted.removeAll(keepingCapacity: true)
        converted.reserveCapacity(count)
        for frame in 0..<count {
            var sum: Float = 0
            for channel in 0..<channels {
                sum += interleaved[frame * channels + channel]
            }
            converted.append(Self.sample(sum / Float(channels)).littleEndian)
        }
        let offset = CAFHeader.offset(ofFrame: frames)
        do {
            try converted.withUnsafeBytes { bytes in
                try DurableFile.write(bytes, to: descriptor, at: offset)
            }
        } catch {
            try? DurableFile.truncate(descriptor, to: offset)
            throw error
        }
        frames += Int64(count)
        if Double(frames - framesOnDrive) >= Self.flushInterval * sampleRate {
            try flushToDrive()
        }
    }

    public func truncate(to frames: Int64) throws {
        guard descriptor >= 0 else { throw SegmentWriterError.closed }
        let frames = max(0, frames)
        guard frames < self.frames else { return }
        try DurableFile.truncate(descriptor, to: CAFHeader.offset(ofFrame: frames))
        self.frames = frames
        framesOnDrive = min(framesOnDrive, frames)
    }

    public func close() throws {
        guard descriptor >= 0 else { return }
        defer {
            Darwin.close(descriptor)
            descriptor = -1
        }
        try withUnsafeBytes(of: CAFHeader.dataSize(frames: frames).bigEndian) { size in
            try DurableFile.write(size, to: descriptor, at: CAFHeader.dataSizeOffset)
        }
        try flushToDrive()
    }

    private func flushToDrive() throws {
        try DurableFile.flushToDrive(descriptor)
        framesOnDrive = frames
    }

    static func sample(_ value: Float) -> Int16 {
        guard !value.isNaN else { return 0 }
        return Int16((min(max(value, -1), 1) * Float(Int16.max)).rounded())
    }
}
