import Darwin
import Foundation

public struct HostTimeReading: Hashable, Sendable {
    public var absolute: UInt64
    public var continuous: UInt64

    public init(absolute: UInt64, continuous: UInt64) {
        self.absolute = absolute
        self.continuous = continuous
    }

    public static func now() -> HostTimeReading {
        let continuous = mach_continuous_time()
        let absolute = mach_absolute_time()
        return HostTimeReading(absolute: absolute, continuous: continuous)
    }

    var slept: UInt64 {
        continuous &- absolute
    }
}

public struct Timebase: Hashable, Sendable {
    public var numer: UInt32
    public var denom: UInt32

    public init(numer: UInt32, denom: UInt32) {
        self.numer = numer
        self.denom = denom
    }

    public static let host: Timebase = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Timebase(numer: info.numer, denom: info.denom)
    }()

    public func seconds(_ ticks: Int64) -> TimeInterval {
        Double(ticks) * Double(numer) / Double(denom) / 1_000_000_000
    }

    func ticks(_ seconds: TimeInterval) -> UInt64 {
        UInt64((seconds * 1_000_000_000 * Double(denom) / Double(numer)).rounded())
    }
}

public struct RecordingClock: Hashable, Sendable {
    public let startedAt: Date
    public let origin: UInt64
    public let timebase: Timebase

    public init(clickedAt click: Date, reading: HostTimeReading, timebase: Timebase = .host) {
        startedAt = BilbyJSON.wholeSeconds(click)
        origin = reading.continuous &- timebase.ticks(click.timeIntervalSince(startedAt))
        self.timebase = timebase
    }

    public func seconds(at reading: HostTimeReading) -> TimeInterval {
        seconds(atHostTime: reading.absolute, readAt: reading)
    }

    public func seconds(atHostTime hostTime: UInt64, readAt reading: HostTimeReading) -> TimeInterval {
        let continuous = hostTime &+ reading.slept
        return timebase.seconds(Int64(bitPattern: continuous &- origin))
    }
}
