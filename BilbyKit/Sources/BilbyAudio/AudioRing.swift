import BilbyCore
import BilbyRing
import CoreAudio

public struct AudioPacket {
    public let hostTime: UInt64
    public let capturedAt: HostTimeReading
    public let channels: Int
    public let samples: UnsafeBufferPointer<Float>

    public var frames: Int {
        samples.count / channels
    }
}

public enum AudioRingError: Error, Equatable {
    case invalidCapacity
}

public final class AudioRing {
    public static var inputProc: AudioDeviceIOProc {
        bilby_ring_input_proc
    }

    private let ring: OpaquePointer

    public convenience init(seconds: Double, sampleRate: Double, channels: Int, firstBuffer: Int = 0) throws {
        guard let samples = Int(exactly: (seconds * sampleRate).rounded(.up) * Double(channels)) else {
            throw AudioRingError.invalidCapacity
        }
        try self.init(sampleCapacity: samples, packetCapacity: max(64, samples / 64), firstBuffer: firstBuffer)
    }

    public init(sampleCapacity: Int, packetCapacity: Int, firstBuffer: Int = 0) throws {
        guard let sampleCapacity = UInt32(exactly: sampleCapacity),
            let packetCapacity = UInt32(exactly: packetCapacity),
            let firstBuffer = UInt32(exactly: firstBuffer),
            let ring = bilby_ring_create(sampleCapacity, packetCapacity, firstBuffer)
        else { throw AudioRingError.invalidCapacity }
        self.ring = ring
    }

    deinit {
        bilby_ring_destroy(ring)
    }

    public var context: UnsafeMutableRawPointer {
        UnsafeMutableRawPointer(ring)
    }

    public var droppedFrames: UInt64 {
        bilby_ring_dropped_frames(ring)
    }

    public func drain(_ body: (AudioPacket) throws -> Void) rethrows {
        var packet = BilbyRingPacket()
        var start: UnsafePointer<Float>?
        while bilby_ring_peek(ring, &packet, &start), let start {
            let channels = Int(packet.channelCount)
            try body(
                AudioPacket(
                    hostTime: packet.hostTime,
                    capturedAt: HostTimeReading(absolute: packet.readAbsolute, continuous: packet.readContinuous),
                    channels: channels,
                    samples: UnsafeBufferPointer(start: start, count: Int(packet.frameCount) * channels)))
            bilby_ring_release(ring)
        }
    }
}

extension RecordingClock {
    public func seconds(of packet: AudioPacket) -> TimeInterval {
        seconds(atHostTime: packet.hostTime, readAt: packet.capturedAt)
    }
}
