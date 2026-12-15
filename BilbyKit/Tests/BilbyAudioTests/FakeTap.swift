import BilbyAudio
import Foundation
import os

@testable import BilbyCore

struct FakeBuffer: Sendable {
    var at: TimeInterval
    var samples: [Float]
    var headsetMicrophone: [Float]?
    var after: Duration = .zero
    var once: Flag?

    static func level(
        _ level: Float, at: TimeInterval, frames: Int, after: Duration = .zero, once: Flag? = nil
    ) -> FakeBuffer {
        FakeBuffer(at: at, samples: [Float](repeating: level, count: frames * 2), after: after, once: once)
    }

    static func headset(call: Float, microphone: Float, at: TimeInterval, frames: Int) -> FakeBuffer {
        FakeBuffer(
            at: at, samples: [Float](repeating: call, count: frames * 2),
            headsetMicrophone: [Float](repeating: microphone, count: frames))
    }
}

struct FakeChange: Sendable {
    let format: SystemAudioFormat
    let happens = Flag(false)
    let isNoticed = Flag(false)
}

struct FakeError: Error, Equatable {}

final class TapLog: Sendable {
    private let calls = OSAllocatedUnfairLock(initialState: [String]())
    private let open = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))

    var openTaps: Int {
        open.withLock { $0.now }
    }

    var mostOpenTaps: Int {
        open.withLock { $0.most }
    }

    func count(_ name: String) -> Int {
        all.count { $0 == name }
    }

    func tapOpened() {
        open.withLock { $0 = ($0.now + 1, max($0.most, $0.now + 1)) }
    }

    func tapClosed() {
        open.withLock { $0.now -= 1 }
    }

    var all: [String] {
        calls.withLock { $0 }
    }

    func record(_ call: String) {
        calls.withLock { $0.append(call) }
    }
}

struct TestTime: Sendable {
    static let click = Date(timeIntervalSince1970: 1_797_244_927)

    let origin: HostTimeReading
    let clock: RecordingClock

    init(origin: HostTimeReading = .now()) {
        self.origin = origin
        clock = RecordingClock(clickedAt: Self.click, reading: origin)
    }

    func hostTime(_ seconds: TimeInterval) -> UInt64 {
        origin.absolute + Timebase.host.ticks(seconds)
    }
}

final class FakeTap: SystemAudioSource {
    private let time: TestTime
    private let log: TapLog
    private let opened: SystemAudioFormat
    private let change: FakeChange?
    private let firstBuffers: [FakeBuffer]
    private let buffers: [FakeBuffer]
    private let lastBuffers: [FakeBuffer]
    private let openError: FakeError?
    private let startError: FakeError?
    private let finishesStarting: Flag
    private let finishesStopping: Flag
    private let stopTakes: Duration
    private var isOpen = false
    private var ring: AudioRing?
    private var producer: FakeProducer?
    private var stopped = false

    init(
        time: TestTime, log: TapLog, format: SystemAudioFormat = SystemAudioFormat(sampleRate: 1_000),
        change: FakeChange? = nil, firstBuffers: [FakeBuffer] = [], buffers: [FakeBuffer] = [],
        lastBuffers: [FakeBuffer] = [], openError: FakeError? = nil, startError: FakeError? = nil,
        finishesStarting: Flag = Flag(true), finishesStopping: Flag = Flag(true), stopTakes: Duration = .zero
    ) {
        self.time = time
        self.log = log
        self.opened = format
        self.change = change
        self.firstBuffers = firstBuffers
        self.buffers = buffers
        self.lastBuffers = lastBuffers
        self.openError = openError
        self.startError = startError
        self.finishesStarting = finishesStarting
        self.finishesStopping = finishesStopping
        self.stopTakes = stopTakes
    }

    func open() throws -> SystemAudioFormat {
        log.record("open")
        if let openError { throw openError }
        isOpen = true
        log.tapOpened()
        return opened
    }

    func format() throws -> SystemAudioFormat {
        if stopped { throw FakeError() }
        guard let change, change.happens.isSet else { return opened }
        change.isNoticed.set(true)
        return change.format
    }

    func start(filling ring: AudioRing) throws {
        log.record("start")
        while !finishesStarting.isSet { usleep(1_000) }
        if let startError { throw startError }
        self.ring = ring
        for buffer in firstBuffers {
            buffer.deliver(to: ring, time: time)
        }
        producer = FakeProducer(ring: ring, time: time, buffers: buffers)
    }

    func stop() {
        log.record("stop")
        stopped = true
        if isOpen {
            while !finishesStopping.isSet { usleep(1_000) }
            isOpen = false
            log.tapClosed()
        }
        guard let ring else { return }
        usleep(UInt32(stopTakes / .microseconds(1)))
        producer = nil
        for buffer in lastBuffers {
            buffer.deliver(to: ring, time: time)
        }
        self.ring = nil
    }
}

extension FakeBuffer {
    fileprivate func deliver(to ring: AudioRing, time: TestTime) {
        guard let headsetMicrophone else {
            TestInput(interleaved: samples, channels: 2).deliver(to: ring, hostTime: time.hostTime(at))
            return
        }
        let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let right = stride(from: 1, to: samples.count, by: 2).map { samples[$0] }
        TestInput(planar: [headsetMicrophone, left, right]).deliver(to: ring, hostTime: time.hostTime(at))
    }
}

private final class FakeProducer {
    private struct Schedule {
        let ring: AudioRing
        let time: TestTime
        let buffers: [FakeBuffer]
        let start: ContinuousClock.Instant
        let stopping: OSAllocatedUnfairLock<Bool>
    }

    private let schedule: UnsafeMutablePointer<Schedule>
    private var thread: pthread_t?

    init(ring: AudioRing, time: TestTime, buffers: [FakeBuffer]) {
        schedule = .allocate(capacity: 1)
        schedule.initialize(
            to: Schedule(
                ring: ring, time: time, buffers: buffers, start: .now,
                stopping: OSAllocatedUnfairLock(initialState: false)))
        pthread_create(&thread, nil, { FakeProducer.run($0) }, schedule)
    }

    deinit {
        schedule.pointee.stopping.withLock { $0 = true }
        if let thread { pthread_join(thread, nil) }
        schedule.deinitialize(count: 1)
        schedule.deallocate()
    }

    private static func run(_ context: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
        let schedule = context.assumingMemoryBound(to: Schedule.self).pointee
        for buffer in schedule.buffers {
            while schedule.start.duration(to: .now) < buffer.after || buffer.once?.isSet == false {
                if schedule.stopping.withLock({ $0 }) { return nil }
                usleep(1_000)
            }
            buffer.deliver(to: schedule.ring, time: schedule.time)
        }
        return nil
    }
}
