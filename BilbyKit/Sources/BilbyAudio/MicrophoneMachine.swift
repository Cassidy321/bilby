import BilbyCore
import BilbyStorage
import Foundation
import os

final class MicrophoneMachine {
    static let openTimeout: TimeInterval = 5
    static let lostAfterFailures = 3
    static let bufferTimeout: TimeInterval = 3
    static let tolerance: TimeInterval = 0.001

    enum Event: Sendable {
        case command(MicrophoneCommand, HostTimeReading, CheckedContinuation<Void, Never>?)
        case source(engine: Int, MicrophoneEvent)
        case started(engine: Int, Result<Void, any Error>)
        case drained
        case wake(Int)
    }

    private enum Phase: Comparable {
        case idle
        case started
        case stopping
        case draining
        case stopped
        case finished
    }

    private enum Retirement {
        case changed
        case failed
    }

    private struct Engine {
        let id: Int
        let deadline: TimeInterval
        var isStarting = true
        var isUp = false
        var hasAudio = false
        var retired: Retirement?
        var microphone: String?
    }

    private struct Segment {
        let start: TimeInterval
        let writer: SegmentWriter

        var end: TimeInterval {
            start + Double(writer.frames) / writer.sampleRate
        }
    }

    private struct Gap {
        let reason: Recording.Gap.Reason
        let start: TimeInterval
    }

    private struct Wake {
        let id: Int
        let at: TimeInterval
        let task: Task<Void, Never>
    }

    private struct Counters {
        var segments = 0
        var failures = 0
        var changes = 0
        var ignoredChanges = 0
        var droppedBuffers = 0
    }

    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "microphone")
    private let source: any MicrophoneSource
    private let timer: any RecordingTimer
    private let store: MeetingStore
    private let meeting: UUID
    private let clock: RecordingClock
    private let mailbox: AsyncStream<Event>.Continuation
    private let reports: AsyncStream<MicrophoneReport>.Continuation
    private let levels: AsyncStream<Float>.Continuation

    private var phase = Phase.idle
    private var isMuted = false
    private var mutedFrom: TimeInterval = 0
    private var stoppedAt: TimeInterval?
    private var audibleFrom: TimeInterval?
    private var audioUntil: TimeInterval?
    private var engine: Engine?
    private var nextEngine = 1
    private var segment: Segment?
    private var gap: Gap?
    private var silentSince: TimeInterval = 0
    private var failures = 0
    private var lastFailure: TimeInterval?
    private var lastChange: TimeInterval?
    private var wake: Wake?
    private var nextWake = 1
    private var meter = MicrophoneLevelMeter()
    private var microphone: String?
    private var published: MicrophoneReport?
    private var waitingForStop: [CheckedContinuation<Void, Never>] = []
    private var counters = Counters()

    init(
        source: any MicrophoneSource, timer: any RecordingTimer, store: MeetingStore, meeting: UUID,
        clock: RecordingClock, mailbox: AsyncStream<Event>.Continuation,
        reports: AsyncStream<MicrophoneReport>.Continuation, levels: AsyncStream<Float>.Continuation
    ) {
        self.source = source
        self.timer = timer
        self.store = store
        self.meeting = meeting
        self.clock = clock
        self.mailbox = mailbox
        self.reports = reports
        self.levels = levels
    }

    func handle(_ event: Event) async {
        switch event {
        case .command(let command, let reading, let done):
            perform(command, at: clock.seconds(at: reading), done)
        case .source(let id, .opened(let microphone)):
            if engine?.id == id { engine?.microphone = microphone }
        case .source(let id, .buffer(let buffer)):
            await receive(buffer, from: id)
        case .source(let id, .configurationChanged):
            configurationChanged(by: id)
        case .started(let id, let result):
            started(id, result)
        case .drained:
            await finishStopping()
        case .wake(let id):
            if let due = wake, due.id == id {
                wake = nil
                checkDelivery(at: due.at)
            }
        }
        await reconcile()
        publish()
    }

    private var isRecording: Bool {
        engine.map { $0.hasAudio && $0.retired == nil } ?? false
    }

    private func now() -> TimeInterval {
        clock.seconds(at: timer.reading())
    }

    private func perform(
        _ command: MicrophoneCommand, at time: TimeInterval, _ done: CheckedContinuation<Void, Never>?
    ) {
        switch command {
        case .start where phase == .idle:
            phase = .started
            silentSince = time
            mutedFrom = max(mutedFrom, time)
        case .mute where phase < .stopping && !isMuted:
            isMuted = true
            mutedFrom = time
        case .unmute where phase < .stopping && isMuted:
            isMuted = false
            audibleFrom = time
        case .stop:
            if phase < .stopping {
                phase = .stopping
                stoppedAt = time
            }
            if let done, phase < .stopped { return waitingForStop.append(done) }
        case .start, .mute, .unmute:
            break
        }
        done?.resume()
    }

    private func receive(_ buffer: MicrophoneBuffer, from id: Int) async {
        guard phase < .stopped, var current = engine, current.id == id, current.retired == nil else {
            counters.droppedBuffers += 1
            return
        }
        if !current.hasAudio {
            current.hasAudio = true
            current.isUp = true
            engine = current
            microphone = current.microphone
            cancelWake()
        }
        await write(buffer)
    }

    private func write(_ buffer: MicrophoneBuffer) async {
        let start = clock.seconds(atHostTime: buffer.hostTime, readAt: buffer.capturedAt)
        let count = buffer.samples.count
        audioUntil = start + Double(count) / buffer.sampleRate
        let frame = { (time: TimeInterval) in
            Int(min(max(((time - start) * buffer.sampleRate).rounded(), 0), Double(count)))
        }
        let first = audibleFrom.map(frame) ?? 0
        let last = min(isMuted ? frame(mutedFrom) : count, stoppedAt.map(frame) ?? count)
        if first < last {
            await append(
                buffer.samples[first..<last], at: start + Double(first) / buffer.sampleRate, rate: buffer.sampleRate)
        } else {
            confirmAudio()
        }
        if isMuted, last < count { closeSegment() }
    }

    private func append(_ samples: ArraySlice<Float>, at start: TimeInterval, rate: Double) async {
        let previousEnd = segment?.end
        if let segment, segment.writer.sampleRate != rate || Recording.jumps(from: segment.end, to: start) {
            closeSegment()
        }
        if segment == nil {
            do {
                let opened = try await store.updateRecording(meeting) {
                    try $0.openSegment(.microphone, at: start, after: previousEnd)
                }
                gap = nil
                silentSince = start
                let writer = try SegmentWriter(creating: store.url(of: opened, for: meeting), sampleRate: rate)
                segment = Segment(start: start, writer: writer)
                counters.segments += 1
            } catch {
                return fail(error)
            }
        }
        guard let segment else { return }
        do {
            try samples.withUnsafeBufferPointer { try segment.writer.append($0, channels: 1) }
        } catch {
            return fail(error)
        }
        confirmAudio()
        meter.add(samples, sampleRate: rate)
        if let level = meter.level(at: now()) { levels.yield(level) }
    }

    private func confirmAudio() {
        failures = 0
        lastFailure = nil
    }

    private func configurationChanged(by id: Int) {
        guard phase == .started, let current = engine, current.id == id, current.retired != .failed else {
            counters.ignoredChanges += 1
            return
        }
        counters.changes += 1
        lastChange = now()
        engine?.retired = .changed
    }

    private func started(_ id: Int, _ result: Result<Void, any Error>) {
        guard let current = engine, current.id == id else { return }
        engine?.isStarting = false
        switch result {
        case .success:
            engine?.isUp = true
        case .failure(let error):
            logger.error(
                "Microphone start \(id, privacy: .public) failed: \(logDescription(of: error), privacy: .public)")
            if current.retired == nil { recordFailure() }
            engine?.retired = .failed
        }
    }

    private func checkDelivery(at time: TimeInterval) {
        guard isRecording, let audioUntil, audioUntil + Self.bufferTimeout <= time + Self.tolerance else { return }
        logger.error("Microphone engine \(self.nextEngine - 1, privacy: .public) stopped delivering")
        engine?.retired = .failed
        recordFailure()
    }

    private func fail(_ error: any Error) {
        logger.error("Microphone track not written: \(logDescription(of: error), privacy: .public)")
        guard engine?.retired == nil else { return }
        engine?.retired = .failed
        recordFailure()
    }

    private func recordFailure() {
        failures += 1
        counters.failures += 1
        lastFailure = now()
    }

    private func reconcile() async {
        switch phase {
        case .idle, .draining, .finished:
            return
        case .stopping:
            return await beginStopping()
        case .stopped:
            return await finishIfIdle()
        case .started:
            break
        }
        if let current = engine, current.retired == nil, !current.hasAudio,
            now() + Self.tolerance >= current.deadline
        {
            logger.error("Microphone start \(current.id, privacy: .public) timed out")
            engine?.retired = .failed
            recordFailure()
        }
        if let current = engine, current.isUp, current.retired != nil {
            await source.stop()
            engine?.isUp = false
        }
        if segment != nil, !isRecording { closeSegment() }
        await updateGap()
        scheduleNext()
    }

    private func updateGap() async {
        guard segment == nil else { return }
        let isSilent = !isRecording && (gap != nil || engine?.retired != nil)
        let wanted: Recording.Gap.Reason? = isMuted ? .muted : isSilent ? .unavailable : nil
        guard let reason = wanted, reason != gap?.reason else { return }
        let start = gap.map { max($0.start, isMuted ? mutedFrom : audibleFrom ?? now()) } ?? silentSince
        do {
            try await store.updateRecording(meeting) { recording in
                recording.closeGap(.microphone, at: start)
                try recording.openGap(.microphone, reason, at: start)
            }
        } catch {
            logger.error("Microphone gap not written: \(logDescription(of: error), privacy: .public)")
        }
        gap = Gap(reason: reason, start: start)
    }

    private func scheduleNext() {
        guard let current = engine else { return begin() }
        if isRecording {
            if wake == nil, let audioUntil { schedule(at: audioUntil + Self.bufferTimeout) }
            return
        }
        if current.retired == nil { return schedule(at: current.deadline) }
        let due = max(
            lastChange.map { $0 + Backoff.calm } ?? -.infinity,
            lastFailure.map { $0 + Backoff.delay(afterFailures: failures) } ?? -.infinity)
        guard now() + Self.tolerance >= due else { return schedule(at: due) }
        guard !current.isStarting else {
            recordFailure()
            return scheduleNext()
        }
        begin()
    }

    private func begin() {
        let id = nextEngine
        nextEngine += 1
        let deadline = now() + Self.openTimeout
        engine = Engine(id: id, deadline: deadline)
        let source = source
        let mailbox = mailbox
        Task {
            do {
                try await source.start { mailbox.yield(.source(engine: id, $0)) }
                mailbox.yield(.started(engine: id, .success(())))
            } catch {
                mailbox.yield(.started(engine: id, .failure(error)))
            }
        }
        schedule(at: deadline)
    }

    private func beginStopping() async {
        cancelWake()
        guard engine?.isUp == true else { return await finishStopping() }
        await source.stop()
        engine?.isUp = false
        phase = .draining
        mailbox.yield(.drained)
    }

    private func finishStopping() async {
        guard phase < .stopped else { return }
        closeSegment()
        if gap != nil {
            let end = stoppedAt ?? now()
            do {
                try await store.updateRecording(meeting) { $0.closeGap(.microphone, at: end) }
            } catch {
                logger.error("Microphone gap not closed: \(logDescription(of: error), privacy: .public)")
            }
            gap = nil
        }
        phase = .stopped
        publish()
        reports.finish()
        levels.finish()
        for done in waitingForStop { done.resume() }
        waitingForStop = []
        await finishIfIdle()
    }

    private func finishIfIdle() async {
        guard phase == .stopped, engine?.isStarting != true else { return }
        phase = .finished
        await source.shutDown()
        logger.info(
            """
            Microphone stopped: \(self.counters.segments, privacy: .public) segments, \
            \(self.nextEngine - 1, privacy: .public) starts, \(self.counters.failures, privacy: .public) failures, \
            \(self.counters.changes, privacy: .public) changes, \
            \(self.counters.ignoredChanges, privacy: .public) ignored changes, \
            \(self.counters.droppedBuffers, privacy: .public) dropped buffers
            """)
        mailbox.finish()
    }

    private func closeSegment() {
        guard let segment else { return }
        self.segment = nil
        silentSince = segment.end
        do {
            try segment.writer.close()
        } catch {
            logger.error("Microphone segment did not close: \(logDescription(of: error), privacy: .public)")
        }
    }

    private func schedule(at deadline: TimeInterval) {
        if let wake, abs(wake.at - deadline) < Self.tolerance { return }
        cancelWake()
        let id = nextWake
        nextWake += 1
        let delay = Duration.seconds(max(0, deadline - now()))
        let timer = timer
        let mailbox = mailbox
        let task = Task {
            do {
                try await timer.sleep(for: delay)
                mailbox.yield(.wake(id))
            } catch {}
        }
        wake = Wake(id: id, at: deadline, task: task)
    }

    private func cancelWake() {
        wake?.task.cancel()
        wake = nil
    }

    private var state: MicrophoneState {
        if phase >= .stopped { return .stopped }
        if isMuted { return .muted(since: mutedFrom) }
        if isRecording { return .recording }
        guard let gap else { return .starting }
        return failures >= Self.lostAfterFailures ? .lost(since: gap.start) : .interrupted(since: gap.start)
    }

    private func publish() {
        guard phase != .idle else { return }
        let report = MicrophoneReport(state: state, microphone: microphone)
        guard report != published else { return }
        published = report
        reports.yield(report)
    }
}
