import AudioToolbox
import Foundation

enum CAFHeader {
    static let bytesPerFrame: Int64 = 2
    static let dataSizeOffset: Int64 = 56
    static let audioOffset: Int64 = 68
    static let unknownDataSize: Int64 = -1

    static func bytes(sampleRate: Double) -> Data {
        var data = Data()
        data.append(bigEndian: kCAF_FileType)
        data.append(bigEndian: UInt16(kCAF_FileVersion_Initial))
        data.append(bigEndian: UInt16(0))
        data.append(bigEndian: kCAF_StreamDescriptionChunkID)
        data.append(bigEndian: Int64(MemoryLayout<CAFAudioDescription>.size))
        data.append(bigEndian: sampleRate.bitPattern)
        data.append(bigEndian: kAudioFormatLinearPCM)
        data.append(bigEndian: CAFFormatFlags.linearPCMFormatFlagIsLittleEndian.rawValue)
        data.append(bigEndian: UInt32(bytesPerFrame))
        data.append(bigEndian: UInt32(1))
        data.append(bigEndian: UInt32(1))
        data.append(bigEndian: UInt32(bytesPerFrame * 8))
        data.append(bigEndian: kCAF_AudioDataChunkID)
        data.append(bigEndian: unknownDataSize)
        data.append(bigEndian: UInt32(0))
        return data
    }

    static func offset(ofFrame frame: Int64) -> Int64 {
        audioOffset + frame * bytesPerFrame
    }

    static func dataSize(frames: Int64) -> Int64 {
        Int64(MemoryLayout<UInt32>.size) + frames * bytesPerFrame
    }
}

extension Data {
    fileprivate mutating func append<Value: FixedWidthInteger>(bigEndian value: Value) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
