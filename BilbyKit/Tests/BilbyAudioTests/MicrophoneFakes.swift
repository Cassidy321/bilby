import Foundation
import Testing
import os

@testable import BilbyAudio
@testable import BilbyCore

final class ManualTimer: RecordingTimer {
    static let origin: UInt64 = 1_000_000_000_000
    static let timebase = Timebase(numer: 1, denom: 1)
    static let rounding = Duration.microseconds(100)

    let origin: HostTimeReading
    let timebase: Timebase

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

    init(
        origin: HostTimeReading = HostTimeReading(absolute: ManualTimer.origin, continuous: ManualTimer.origin),
        timebase: Timebase = ManualTimer.timebase
    ) {
        self.origin = origin
        self.timebase = timebase
    }

    var now: Double {
        Self.seconds(state.withLock { $0.now })
    }

    var deadlines: [Double] {
        state.withLock { $0.sleepers.map(\.deadline) }.map(Self.seconds).sorted()
    }

    func sleeps(until seconds: Double) -> Int {
        deadlines.count { abs($0 - seconds) < Self.seconds(Self.rounding) }
    }

    func reading() -> HostTimeReading {
        reading(at: now)
    }

    func reading(at seconds: Double) -> HostTimeReading {
        let ticks = timebase.ticks(seconds)
        return HostTimeReading(absolute: origin.absolute + ticks, continuous: origin.continuous + ticks)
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
            let due = state.sleepers.filter { $0.deadline <= target + Self.rounding }
            state.sleepers.removeAll { $0.deadline <= target + Self.rounding }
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
        var name: String?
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
        var spokenWhileStopping: [(from: Double, to: Double, level: Float)] = []
    }

    let timer: ManualTimer
    let finishesStopping = Flag(true)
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

    func isCalled(_ name: String) {
        state.withLock { $0.name = name }
    }

    func then(_ outcomes: Outcome...) {
        state.withLock { $0.outcomes += outcomes }
    }

    func otherwise(_ outcome: Outcome) {
        state.withLock { $0.otherwise = outcome }
    }

    func start(delivering deliver: @escaping @Sendable (MicrophoneEvent) -> Void) async throws {
        let now = timer.now
        deliver(.opened(microphone: state.withLock { $0.name }))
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
        while !finishesStopping.isSet { try? await Task.sleep(for: .milliseconds(1)) }
        let late = state.withLock { state in
            state.stops += 1
            defer { state.spokenWhileStopping = [] }
            return state.isRunning ? state.spokenWhileStopping : []
        }
        for speech in late { speak(from: speech.from, to: speech.to, level: speech.level) }
        state.withLock { $0.isRunning = false }
    }

    func speakWhileStopping(from start: Double, to end: Double, level: Float = 0.25) {
        state.withLock { $0.spokenWhileStopping.append((start, end, level)) }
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

final class StreamLog<Element: Sendable>: Sendable {
    private let elements = OSAllocatedUnfairLock(initialState: [Element]())
    private let finished = OSAllocatedUnfairLock(initialState: false)

    convenience init(_ stream: AsyncStream<Element>) {
        self.init(stream) { $0 }
    }

    init<Source: Sendable>(_ stream: AsyncStream<Source>, _ element: @escaping @Sendable (Source) -> Element) {
        Task { [elements, finished] in
            for await source in stream {
                elements.withLock { $0.append(element(source)) }
            }
            finished.withLock { $0 = true }
        }
    }

    var isFinished: Bool {
        finished.withLock { $0 }
    }

    var all: [Element] {
        elements.withLock { $0 }
    }

    var last: Element? {
        all.last
    }
}

func rounded(_ value: Double) -> Double {
    (value * 1_000).rounded() / 1_000
}

func eventually(
    _ what: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(30)
    while clock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("Never happened: \(what())", sourceLocation: sourceLocation)
}
