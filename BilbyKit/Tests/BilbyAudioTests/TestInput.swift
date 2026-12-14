import AVFoundation
import BilbyAudio
import CoreAudio
import Foundation

struct TestInput: ~Copyable {
    let list: UnsafeMutableAudioBufferListPointer
    private let channels: [UnsafeMutablePointer<Float>]

    init(planar: [[Float]]) {
        list = AudioBufferList.allocate(maximumBuffers: max(1, planar.count))
        list.count = planar.count
        channels = planar.map { samples in
            let channel = UnsafeMutablePointer<Float>.allocate(capacity: max(1, samples.count))
            channel.initialize(from: samples, count: samples.count)
            return channel
        }
        for (index, samples) in planar.enumerated() {
            list[index] = AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(samples.count * MemoryLayout<Float>.size),
                mData: channels[index])
        }
    }

    init(interleaved: [Float], channels count: Int) {
        list = AudioBufferList.allocate(maximumBuffers: 1)
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: max(1, interleaved.count))
        samples.initialize(from: interleaved, count: interleaved.count)
        channels = [samples]
        list[0] = AudioBuffer(
            mNumberChannels: UInt32(count), mDataByteSize: UInt32(interleaved.count * MemoryLayout<Float>.size),
            mData: samples)
    }

    deinit {
        for channel in channels { channel.deallocate() }
        free(list.unsafeMutablePointer)
    }

    func deliver(to ring: AudioRing, hostTime: UInt64, hostTimeValid: Bool = true, now: UInt64 = 0) {
        var input = AudioTimeStamp()
        input.mHostTime = hostTime
        input.mFlags = hostTimeValid ? .hostTimeValid : .sampleTimeValid
        var current = AudioTimeStamp()
        current.mHostTime = now
        current.mFlags = .hostTimeValid
        var outputTime = current
        let output = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(output.unsafeMutablePointer) }
        _ = AudioRing.inputProc(
            0, &current, list.unsafePointer, &input, output.unsafeMutablePointer, &outputTime, ring.context)
    }
}

struct ReceivedPacket {
    var hostTime: UInt64
    var channels: Int
    var samples: [Float]

    init(_ packet: AudioPacket) {
        hostTime = packet.hostTime
        channels = packet.channels
        samples = Array(packet.samples)
    }
}

extension AudioRing {
    func received() -> [ReceivedPacket] {
        var packets: [ReceivedPacket] = []
        drain { packets.append(ReceivedPacket($0)) }
        return packets
    }
}

enum SegmentFile {
    static func samples(of url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var samples: [Int16] = []
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.int16ChannelData?[0] else { break }
            samples += UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        }
        return samples
    }

    static func dataSize(of url: URL) throws -> Int64 {
        try Data(contentsOf: url)[56..<64].reduce(0) { $0 << 8 | Int64($1) }
    }
}
