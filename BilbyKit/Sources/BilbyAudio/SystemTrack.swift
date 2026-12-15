import BilbyCore
import BilbyStorage
import Foundation
import os

actor SystemTrack {
    struct Snapshot: Sendable {
        var isRecording = false
        var level: Float?
        var heardNothing = false
    }

    static let silenceGrace: Duration = .seconds(45)

    private enum Phase {
        case idle
        case running
        case stopped
    }

    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "system-audio")
    private let store: MeetingStore
    private let meeting: UUID
    private let clock: RecordingClock
    private let timer: any RecordingTimer
    private let makeTap: @Sendable () -> sending any SystemAudioSource
    private let silenceGrace: TimeInterval

    private var phase = Phase.idle
    private var capture: SystemAudioCapture?
    private var opening = false
    private var waiting: (id: Int, task: Task<Void, Never>)?
    private var haltedAt: TimeInterval?
    private var isInterrupted = false
    private var listeningSince: TimeInterval?
    private var heardSound = false
    private var level: Float?
    private var scheduled = 0
    private var opens = 0
    private var failures = 0

    init(
        store: MeetingStore, meeting: UUID, clock: RecordingClock, timer: any RecordingTimer,
        silenceGrace: Duration, makeTap: @escaping @Sendable () -> sending any SystemAudioSource
    ) {
        self.store = store
        self.meeting = meeting
        self.clock = clock
        self.timer = timer
        self.silenceGrace = silenceGrace / .seconds(1)
        self.makeTap = makeTap
    }

    var snapshot: Snapshot {
        let listened = listeningSince.map { clock.seconds(at: timer.reading()) - $0 } ?? 0
        return Snapshot(
            isRecording: capture != nil, level: capture == nil ? nil : level,
            heardNothing: !heardSound && listened >= silenceGrace)
    }

    func start() {
        guard phase == .idle else { return }
        phase = .running
        scheduleOpen(after: 0)
    }

    func pause(at time: TimeInterval) async {
        guard phase == .running else { return }
        phase = .idle
        await halt(at: time)
    }

    func stop(at time: TimeInterval) async {
        let wasRunning = phase == .running
        phase = .stopped
        if wasRunning { await halt(at: time) }
    }

    private func halt(at time: TimeInterval) async {
        haltedAt = time
        waiting?.task.cancel()
        waiting = nil
        if let capture { await retire(capture, cuttingAt: time) }
        if isInterrupted {
            isInterrupted = false
            await write { $0.closeGap(.system, at: time) }
        }
    }

    private func retire(_ capture: SystemAudioCapture, cuttingAt cut: TimeInterval? = nil) async {
        if self.capture === capture { self.capture = nil }
        do {
            try await capture.stop(cuttingAt: cut)
        } catch {
            logger.error("Call audio stopped: \(logDescription(of: error), privacy: .public)")
        }
        let counters = await capture.counters
        logger.info(
            """
            Call audio capture ended after open \(self.opens, privacy: .public): \
            \(counters.buffers, privacy: .public) buffers, \(counters.silentBuffers, privacy: .public) silent, \
            \(counters.framesWritten, privacy: .public) frames, \(counters.droppedFrames, privacy: .public) dropped \
            frames, \(counters.segments, privacy: .public) segments
            """)
    }

    private func scheduleOpen(after delay: TimeInterval) {
        guard phase == .running, capture == nil, !opening, waiting == nil else { return }
        let timer = timer
        scheduled += 1
        let id = scheduled
        let task = Task {
            if delay > 0 {
                guard (try? await timer.sleep(for: .seconds(delay))) != nil else { return }
            }
            await self.open(id)
        }
        waiting = (id, task)
    }

    private func open(_ id: Int) async {
        guard waiting?.id == id else { return }
        waiting = nil
        guard phase == .running else { return }
        let capture = SystemAudioCapture(store: store, meeting: meeting, clock: clock, source: makeTap())
        opening = true
        opens += 1
        let attempt = clock.seconds(at: timer.reading())
        listeningSince = listeningSince ?? attempt
        do {
            try await capture.start()
        } catch {
            opening = false
            logger.error("Call audio did not start: \(logDescription(of: error), privacy: .public)")
            if !isInterrupted, phase == .running {
                isInterrupted = true
                await write { try $0.openGap(.system, .unavailable, at: attempt) }
            }
            return failed()
        }
        opening = false
        guard phase == .running else { return await retire(capture, cuttingAt: haltedAt) }
        self.capture = capture
        level = nil
        if isInterrupted {
            isInterrupted = false
            let back = clock.seconds(at: timer.reading())
            await write { $0.closeGap(.system, at: back) }
        }
        Task {
            for await report in capture.reports {
                self.received(report, from: capture)
            }
            await self.ended(capture)
        }
    }

    private func received(_ report: SystemAudioCapture.Report, from capture: SystemAudioCapture) {
        guard self.capture === capture else { return }
        if report.hearing != .noBuffer { failures = 0 }
        if report.hearing == .sound { heardSound = true }
        level = report.level
    }

    private func ended(_ capture: SystemAudioCapture) async {
        guard self.capture === capture else { return }
        await retire(capture)
        isInterrupted = true
        failed()
    }

    private func failed() {
        failures += 1
        scheduleOpen(after: max(Backoff.calm, Backoff.delay(afterFailures: failures)))
    }

    private func write(_ change: @escaping @Sendable (inout Recording) throws -> Void) async {
        do {
            try await store.updateRecording(meeting, change)
        } catch {
            logger.error("Call audio gap not written: \(logDescription(of: error), privacy: .public)")
        }
    }
}
