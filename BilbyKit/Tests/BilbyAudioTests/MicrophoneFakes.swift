import BilbyCore
import Foundation
import Testing
import os

@testable import BilbyAudio

final class ManualTimer: MicrophoneTimer {
    static let origin: UInt64 = 1_000_000_000_000
    static let timebase = Timebase(numer: 1, denom: 1)

    private struct Sleeper {
        let id: Int
        let deadline: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Duration.zero
        var sleepers: [Sleeper] = []
        var cancelled: Set<Int> = []
        var nextID = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var now: Double {
        Self.seconds(state.withLock { $0.now })
    }

    var deadlines: [Double] {
        state.withLock { $0.sleepers.map(\.deadline) }.map(Self.seconds).sorted()
    }

    func reading() -> HostTimeReading {
        reading(at: now)
    }

    func reading(at seconds: Double) -> HostTimeReading {
        let ticks = Self.origin + UInt64((seconds * 1_000_000_000).rounded())
        return HostTimeReading(absolute: ticks, continuous: ticks)
    }

    func sleep(for duration: Duration) async throws {
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = state.withLock { state in
                    if state.cancelled.remove(id) != nil { return true }
                    state.sleepers.append(Sleeper(id: id, deadline: state.now + duration, continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)
                    return nil
                }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(to seconds: Double) {
        let target = Duration.seconds(seconds)
        let due = state.withLock { state in
            state.now = max(state.now, target)
            let due = state.sleepers.filter { $0.deadline <= target + .microseconds(1) }
            state.sleepers.removeAll { $0.deadline <= target + .microseconds(1) }
            return due.sorted { $0.deadline < $1.deadline }
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    private static func seconds(_ duration: Duration) -> Double {
        duration / .seconds(1)
    }
}

final class FakeMicrophone: MicrophoneSource {
    enum Outcome: Sendable {
        case succeed
        case fail
        case hang
    }

    static let cannotPerformIO = NSError(domain: "com.apple.coreaudio.avfaudio", code: 560_227_702)

    private struct State {
        var sampleRate: Double = 48_000
        var outcomes: [Outcome] = []
        var otherwise = Outcome.succeed
        var deliver: (@Sendable (MicrophoneEvent) -> Void)?
        var isRunning = false
        var starts: [Double] = []
        var startsInFlight = 0
        var mostStartsInFlight = 0
        var stops = 0
        var shutDowns = 0
        var hung: CheckedContinuation<Void, any Error>?
    }

    let timer: ManualTimer
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(timer: ManualTimer) {
        self.timer = timer
    }

    var starts: [Double] { state.withLock { $0.starts } }
    var mostStartsInFlight: Int { state.withLock { $0.mostStartsInFlight } }
    var isRunning: Bool { state.withLock { $0.isRunning } }
    var isHanging: Bool { state.withLock { $0.hung != nil } }
    var stops: Int { state.withLock { $0.stops } }
    var shutDowns: Int { state.withLock { $0.shutDowns } }

    func then(_ outcomes: Outcome...) {
        state.withLock { $0.outcomes += outcomes }
    }

    func otherwise(_ outcome: Outcome) {
        state.withLock { $0.otherwise = outcome }
    }

    func start(delivering deliver: @escaping @Sendable (MicrophoneEvent) -> Void) async throws {
        let now = timer.now
        let outcome = state.withLock { state in
            state.starts.append(now)
            state.startsInFlight += 1
            state.mostStartsInFlight = max(state.mostStartsInFlight, state.startsInFlight)
            state.deliver = deliver
            return state.outcomes.isEmpty ? state.otherwise : state.outcomes.removeFirst()
        }
        defer { state.withLock { $0.startsInFlight -= 1 } }
        switch outcome {
        case .succeed:
            state.withLock { $0.isRunning = true }
        case .fail:
            throw Self.cannotPerformIO
        case .hang:
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.hung = continuation }
            }
            state.withLock { $0.isRunning = true }
        }
    }

    func release() {
        let hung = state.withLock { state in
            defer { state.hung = nil }
            return state.hung
        }
        hung?.resume()
    }

    func stop() async {
        state.withLock { state in
            state.stops += 1
            state.isRunning = false
        }
    }

    func shutDown() async {
        state.withLock { state in
            state.shutDowns += 1
            state.isRunning = false
            state.deliver = nil
        }
    }

    func speak(from start: Double, to end: Double, level: Float = 0.25) {
        let (deliver, sampleRate, isRunning) = state.withLock { ($0.deliver, $0.sampleRate, $0.isRunning) }
        guard isRunning, let deliver else {
            Issue.record("Nothing runs to speak into at \(start)")
            return
        }
        var from = start
        while from < end - 1e-9 {
            let to = min(end, from + 0.1)
            let frames = Int((to * sampleRate).rounded()) - Int((from * sampleRate).rounded())
            let reading = timer.reading(at: from)
            deliver(
                .buffer(
                    MicrophoneBuffer(
                        hostTime: reading.absolute, capturedAt: reading, sampleRate: sampleRate,
                        samples: [Float](repeating: level, count: frames))))
            from = to
        }
    }

    func changeConfiguration(toRate sampleRate: Double? = nil) {
        let deliver = state.withLock { state in
            if let sampleRate { state.sampleRate = sampleRate }
            state.isRunning = false
            return state.deliver
        }
        deliver?(.configurationChanged)
    }
}

final class StateLog: Sendable {
    private let states = OSAllocatedUnfairLock(initialState: [MicrophoneState]())
    private let finished = OSAllocatedUnfairLock(initialState: false)

    init(_ stream: AsyncStream<MicrophoneState>) {
        Task { [states, finished] in
            for await state in stream {
                states.withLock { $0.append(state) }
            }
            finished.withLock { $0 = true }
        }
    }

    var isFinished: Bool {
        finished.withLock { $0 }
    }

    var all: [MicrophoneState] {
        states.withLock { $0 }
    }

    var last: MicrophoneState? {
        all.last
    }
}

func eventually(
    _ what: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while clock.now < deadline {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("Never happened: \(what())", sourceLocation: sourceLocation)
}
