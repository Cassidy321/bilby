import BilbyCore
import BilbyStorage
import Dispatch
import Foundation

public actor SystemAudioCapture {
    public enum Hearing: Sendable, Hashable {
        case noBuffer
        case onlySilence
        case sound
    }

    public struct Report: Sendable, Hashable {
        public var hearing: Hearing
        public var heardNothingFromTheCall: Bool
        public var level: Float?
    }

    public struct Counters: Sendable, Hashable {
        public var buffers = 0
        public var silentBuffers = 0
        public var framesWritten: Int64 = 0
        public var droppedFrames: UInt64 = 0
        public var segments = 0
    }

    public enum CaptureError: Error, Hashable {
        case alreadyStarted
        case formatChanged
    }

    private enum Phase {
        case idle
        case running
        case stopping
        case finished
    }

    private struct NeedsSegment: Error {
        let start: TimeInterval
    }

    public static let silenceGrace: Duration = .seconds(45)
    static let drainInterval: Duration = .milliseconds(50)
    static let ringSeconds: Double = 4
    static let allowedDrift: TimeInterval = 0.1

    public nonisolated let reports: AsyncStream<Report>
    private let publisher: AsyncStream<Report>.Continuation
    private let queue = DispatchSerialQueue(label: "io.github.cassidy321.bilby.system-audio", qos: .userInitiated)
    private let store: MeetingStore
    private let meeting: UUID
    private let clock: RecordingClock
    private let source: any SystemAudioSource
    private let silenceGrace: Duration

    public private(set) var format: SystemAudioFormat?
    private var phase = Phase.idle
    private var ring: AudioRing?
    private var writer: SegmentWriter?
    private var segmentStart: TimeInterval = 0
    private var trackEnd: TimeInterval?
    private var meter: LevelMeter?
    private var hearing = Hearing.noBuffer
    private var tally = Counters()
    private var listeningSince: ContinuousClock.Instant?
    private var lastReport: Report?
    private var failure: (any Error)?
    private var drainTask: Task<Void, Never>?
    private var stopTask: Task<Void, any Error>?

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    public init(
        store: MeetingStore, meeting: UUID, clock: RecordingClock,
        source: sending any SystemAudioSource = ProcessTap(),
        silenceGrace: Duration = SystemAudioCapture.silenceGrace
    ) {
        self.store = store
        self.meeting = meeting
        self.clock = clock
        self.source = source
        self.silenceGrace = silenceGrace
        let (reports, publisher) = AsyncStream.makeStream(of: Report.self, bufferingPolicy: .bufferingNewest(1))
        self.reports = reports
        self.publisher = publisher
    }

    deinit {
        publisher.finish()
    }

    public var counters: Counters {
        var counters = tally
        counters.droppedFrames = ring?.droppedFrames ?? 0
        return counters
    }

    public func start() throws {
        guard phase == .idle else { throw CaptureError.alreadyStarted }
        phase = .running
        do {
            let format = try source.open()
            let ring = try AudioRing(
                seconds: Self.ringSeconds, sampleRate: format.sampleRate, channels: format.channels,
                firstBuffer: format.firstTapBuffer)
            self.format = format
            self.ring = ring
            meter = LevelMeter(sampleRate: format.sampleRate)
            try source.start(filling: ring)
        } catch {
            finish(failing: nil)
            throw error
        }
        listeningSince = .now
        drainTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: SystemAudioCapture.drainInterval)
                guard let self, await self.tick() else { return }
            }
        }
    }

    public func stop() async throws {
        let task = stopTask ?? Task { try await self.stopping() }
        stopTask = task
        try await task.value
    }

    private func stopping() async throws {
        if phase == .running {
            phase = .stopping
            source.stop()
            drainTask?.cancel()
        }
        await drainTask?.value
        if phase == .stopping {
            do {
                try await drain()
                try writer?.close()
            } catch {
                await fail(error)
            }
        }
        finish(failing: nil)
        if let failure { throw failure }
    }

    private func tick() async -> Bool {
        guard phase == .running else { return false }
        do {
            guard try source.format() == format else { throw CaptureError.formatChanged }
            try await drain()
        } catch {
            await fail(error)
            return false
        }
        publish()
        return true
    }

    private func fail(_ error: any Error) async {
        let now = HostTimeReading.now()
        let end = trackEnd ?? clock.seconds(atHostTime: now.absolute, readAt: now)
        finish(failing: error)
        try? await store.updateRecording(meeting) { try $0.openGap(.system, .unavailable, at: end) }
    }

    private func finish(failing error: (any Error)?) {
        if let error, failure == nil { failure = error }
        guard phase != .finished else { return }
        phase = .finished
        source.stop()
        drainTask?.cancel()
        try? writer?.close()
        writer = nil
        publisher.finish()
    }

    private func drain() async throws {
        guard let ring, let sampleRate = format?.sampleRate else { return }
        while true {
            do {
                try ring.drain { try record($0) }
                return
            } catch let request as NeedsSegment {
                try await openSegment(at: request.start, sampleRate: sampleRate)
            }
        }
    }

    private func record(_ packet: AudioPacket) throws {
        guard packet.channels == format?.channels else { throw CaptureError.formatChanged }
        let start = clock.seconds(of: packet)
        guard let writer, continues(writer, at: start) else {
            throw NeedsSegment(start: start)
        }
        try writer.append(packet.samples, channels: packet.channels)
        trackEnd = segmentStart + Double(writer.frames) / writer.sampleRate
        tally.buffers += 1
        tally.framesWritten += Int64(packet.frames)
        if packet.samples.contains(where: { $0 != 0 }) {
            hearing = .sound
        } else {
            tally.silentBuffers += 1
            if hearing == .noBuffer { hearing = .onlySilence }
        }
        meter?.add(packet.samples, channels: packet.channels)
    }

    private func continues(_ writer: SegmentWriter, at start: TimeInterval) -> Bool {
        let expected = segmentStart + Double(writer.frames) / writer.sampleRate
        return abs(start - expected) <= Self.allowedDrift
    }

    private func openSegment(at start: TimeInterval, sampleRate: Double) async throws {
        trackEnd = trackEnd ?? start
        let previous = writer
        writer = nil
        try previous?.close()
        let segment = try await store.updateRecording(meeting) { try $0.openSegment(.system, at: start) }
        writer = try SegmentWriter(creating: store.url(of: segment, for: meeting), sampleRate: sampleRate)
        segmentStart = start
        tally.segments += 1
    }

    private func publish() {
        let report = Report(hearing: hearing, heardNothingFromTheCall: heardNothing, level: meter?.latest)
        guard report != lastReport else { return }
        lastReport = report
        publisher.yield(report)
    }

    private var heardNothing: Bool {
        guard hearing != .sound, let listeningSince else { return false }
        return listeningSince.duration(to: .now) >= silenceGrace
    }
}
