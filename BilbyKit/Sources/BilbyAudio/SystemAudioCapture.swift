import BilbyCore
import BilbyStorage
import Dispatch
import Foundation

actor SystemAudioCapture {
    enum Hearing: Sendable, Hashable {
        case noBuffer
        case onlySilence
        case sound
    }

    struct Report: Sendable, Hashable {
        var hearing: Hearing
        var level: Float?
        var silentSince: TimeInterval?
    }

    struct Counters: Sendable, Hashable {
        var buffers = 0
        var silentBuffers = 0
        var framesWritten: Int64 = 0
        var droppedFrames: UInt64 = 0
        var segments = 0
    }

    enum CaptureError: Error, Hashable {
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

    static let drainInterval: Duration = .milliseconds(50)
    static let ringSeconds: Double = 4

    nonisolated let reports: AsyncStream<Report>
    private let publisher: AsyncStream<Report>.Continuation
    private let queue = DispatchSerialQueue(label: "io.github.cassidy321.bilby.system-audio", qos: .userInitiated)
    private let store: MeetingStore
    private let meeting: UUID
    private let clock: RecordingClock
    private let source: any SystemAudioSource

    private var format: SystemAudioFormat?
    private var phase = Phase.idle
    private var ring: AudioRing?
    private var writer: SegmentWriter?
    private var segmentStart: TimeInterval = 0
    private var trackEnd: TimeInterval?
    private var cut: TimeInterval?
    private var meter: LevelMeter?
    private var hearing = Hearing.noBuffer
    private var silentSince: TimeInterval?
    private var isHolding: Bool
    private var heldFrom: TimeInterval?
    private var tally = Counters()
    private var lastReport: Report?
    private var failure: (any Error)?
    private var drainTask: Task<Void, Never>?
    private var stopTask: Task<Void, any Error>?

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(
        store: MeetingStore, meeting: UUID, clock: RecordingClock,
        source: sending any SystemAudioSource, holding: Bool = false
    ) {
        self.store = store
        self.meeting = meeting
        self.clock = clock
        self.source = source
        isHolding = holding
        let (reports, publisher) = AsyncStream.makeStream(of: Report.self, bufferingPolicy: .bufferingNewest(1))
        self.reports = reports
        self.publisher = publisher
    }

    deinit {
        publisher.finish()
    }

    var counters: Counters {
        var counters = tally
        counters.droppedFrames = ring?.droppedFrames ?? 0
        return counters
    }

    var heldSound: TimeInterval? {
        phase == .running ? heldFrom : nil
    }

    func hasOnlyHeardSilence(since time: TimeInterval) -> Bool {
        guard phase == .running, let silentSince else { return false }
        return silentSince <= time && segmentStart <= time
    }

    func giveWay(at sound: TimeInterval) async -> TimeInterval? {
        guard phase == .running else { return trackEnd }
        phase = .stopping
        cut = sound
        await closeTrack()
        return trackEnd
    }

    func takeOver(after end: TimeInterval?) async {
        guard isHolding else { return }
        isHolding = false
        trackEnd = end
        if phase == .finished { await openGap() }
    }

    func start() throws {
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
        drainTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: SystemAudioCapture.drainInterval)
                guard let self, await self.tick() else { return }
            }
        }
    }

    func stop(cuttingAt cut: TimeInterval? = nil) async throws {
        if self.cut == nil { self.cut = cut }
        let task = stopTask ?? Task { try await self.stopping() }
        stopTask = task
        try await task.value
    }

    private func stopping() async throws {
        if phase == .running {
            phase = .stopping
            source.stop()
        }
        await closeTrack()
        finish(failing: nil)
        if let failure { throw failure }
    }

    private func closeTrack() async {
        drainTask?.cancel()
        await drainTask?.value
        guard phase == .stopping else { return }
        do {
            try await drain()
            try dropTheSilenceAfterTheCut()
            try writer?.close()
            writer = nil
        } catch {
            await fail(error)
        }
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
        finish(failing: error)
        if !isHolding { await openGap() }
    }

    private func openGap() async {
        let end = trackEnd ?? clock.seconds(at: .now())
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
                guard !isHolding else {
                    heldFrom = request.start
                    hearing = .sound
                    return
                }
                try await openSegment(at: request.start, sampleRate: sampleRate)
            }
        }
    }

    private func record(_ packet: AudioPacket) throws {
        guard packet.channels == format?.channels else { throw CaptureError.formatChanged }
        let start = clock.seconds(of: packet)
        let samples = beforeTheCut(packet, startingAt: start)
        guard !samples.isEmpty else { return }
        let hasSound = samples.contains { $0 != 0 }
        if isHolding, !hasSound { return }
        guard let writer, !Recording.jumps(from: end(of: writer), to: start) else {
            throw NeedsSegment(start: start)
        }
        try writer.append(samples, channels: packet.channels)
        trackEnd = end(of: writer)
        tally.buffers += 1
        tally.framesWritten += Int64(samples.count / packet.channels)
        if hasSound {
            hearing = .sound
            silentSince = nil
        } else {
            tally.silentBuffers += 1
            silentSince = silentSince ?? start
            if hearing == .noBuffer { hearing = .onlySilence }
        }
        meter?.add(samples, channels: packet.channels)
    }

    private func beforeTheCut(_ packet: AudioPacket, startingAt start: TimeInterval) -> UnsafeBufferPointer<Float> {
        guard let cut, let sampleRate = format?.sampleRate else { return packet.samples }
        let frames = min(max(Int(((cut - start) * sampleRate).rounded()), 0), packet.frames)
        return UnsafeBufferPointer(rebasing: packet.samples[..<(frames * packet.channels)])
    }

    private func dropTheSilenceAfterTheCut() throws {
        guard let writer, let cut, let silentSince, silentSince <= cut else { return }
        try writer.truncate(to: Int64(((cut - segmentStart) * writer.sampleRate).rounded()))
        trackEnd = end(of: writer)
    }

    private func end(of writer: SegmentWriter) -> TimeInterval {
        segmentStart + Double(writer.frames) / writer.sampleRate
    }

    private func openSegment(at start: TimeInterval, sampleRate: Double) async throws {
        let previous = writer
        let previousEnd = trackEnd
        trackEnd = trackEnd ?? start
        writer = nil
        try previous?.close()
        let segment = try await store.updateRecording(meeting) {
            try $0.openSegment(.system, at: start, after: previousEnd)
        }
        trackEnd = start
        writer = try SegmentWriter(creating: store.url(of: segment, for: meeting), sampleRate: sampleRate)
        segmentStart = start
        tally.segments += 1
    }

    private func publish() {
        let report = Report(hearing: hearing, level: meter?.latest, silentSince: silentSince)
        guard report != lastReport else { return }
        lastReport = report
        publisher.yield(report)
    }
}
