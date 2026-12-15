import Accelerate
import Foundation

final class SampleFile {
    private static let scale = Float(Int16.max)
    private static let sampleSize = MemoryLayout<Int16>.size

    private let descriptor: Int32
    private(set) var count = 0

    init(in folder: URL) throws {
        let url = folder.appending(path: ".\(UUID().uuidString).partial")
        descriptor = try DurableFile.open(url, flags: O_RDWR | O_CREAT | O_EXCL)
        unlink(url.path)
    }

    deinit { close(descriptor) }

    func append(_ samples: [Float]) throws {
        let scaled = vDSP.multiply(Self.scale, vDSP.clip(samples, to: -1...1))
        let converted = vDSP.floatingPointToInteger(scaled, integerType: Int16.self, rounding: .towardNearestInteger)
        try converted.withUnsafeBytes { bytes in
            try DurableFile.write(bytes, to: descriptor, at: Int64(count * Self.sampleSize))
        }
        count += samples.count
    }

    func samples(in range: Range<Int>) throws -> [Float] {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        var stored = [Int16](repeating: 0, count: range.count)
        try stored.withUnsafeMutableBytes { bytes in
            try DurableFile.read(bytes, from: descriptor, at: Int64(range.lowerBound * Self.sampleSize))
        }
        return vDSP.divide(vDSP.integerToFloatingPoint(stored, floatingPointType: Float.self), Self.scale)
    }
}
