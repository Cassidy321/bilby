import BilbyCore
import Foundation
import os

@testable import BilbyAudio

final class TapFactory: Sendable {
    struct Plan: Sendable {
        var buffers: [FakeBuffer] = []
        var lastBuffers: [FakeBuffer] = []
        var change: FakeChange?
        var startError: FakeError?
        var finishesStarting = Flag(true)
        var finishesStopping = Flag(true)
    }

    let log: TapLog
    private let time: TestTime
    private let plans: OSAllocatedUnfairLock<[Plan]>

    init(time: TestTime, log: TapLog, plans: [Plan] = []) {
        self.time = time
        self.log = log
        self.plans = OSAllocatedUnfairLock(initialState: plans)
    }

    func then(_ plan: Plan) {
        plans.withLock { $0.append(plan) }
    }

    func make() -> sending any SystemAudioSource {
        let plan = plans.withLock { $0.isEmpty ? Plan() : $0.removeFirst() }
        return FakeTap(
            time: time, log: log, change: plan.change, buffers: plan.buffers, lastBuffers: plan.lastBuffers,
            startError: plan.startError, finishesStarting: plan.finishesStarting,
            finishesStopping: plan.finishesStopping)
    }
}

final class MicrophoneFactory: Sendable {
    private let timer: ManualTimer
    private let log: TapLog
    private let made = OSAllocatedUnfairLock(initialState: [FakeMicrophone]())
    private let failing = Flag(false)
    private let name = OSAllocatedUnfairLock(initialState: String?.none)

    init(timer: ManualTimer, log: TapLog) {
        self.timer = timer
        self.log = log
    }

    var all: [FakeMicrophone] {
        made.withLock { $0 }
    }

    var last: FakeMicrophone? {
        all.last
    }

    func areCalled(_ name: String) {
        self.name.withLock { $0 = name }
    }

    func failEveryStart() {
        failing.set(true)
    }

    func make() -> any MicrophoneSource {
        log.record("microphone")
        let microphone = FakeMicrophone(timer: timer)
        if failing.isSet { microphone.otherwise(.fail) }
        if let name = name.withLock({ $0 }) { microphone.isCalled(name) }
        made.withLock { $0.append(microphone) }
        return microphone
    }
}

final class FakeDisk: Sendable {
    private struct State {
        var available: Int64
        var hangs = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(available: Int64) {
        state = OSAllocatedUnfairLock(initialState: State(available: available))
    }

    var isHanging: Bool {
        state.withLock { !$0.waiting.isEmpty }
    }

    func set(_ available: Int64) {
        state.withLock { $0.available = available }
    }

    func hang() {
        state.withLock { $0.hangs = true }
    }

    func release() {
        let waiting = state.withLock { state in
            state.hangs = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func available() async -> Int64 {
        await withCheckedContinuation { continuation in
            let hangs = state.withLock { state in
                if state.hangs { state.waiting.append(continuation) }
                return state.hangs
            }
            if !hangs { continuation.resume() }
        }
        return state.withLock { $0.available }
    }
}

final class GateTimer: RecordingTimer {
    private let timer: ManualTimer
    private let gate = OSAllocatedUnfairLock(initialState: [CheckedContinuation<Void, Never>]())

    init(_ timer: ManualTimer) {
        self.timer = timer
    }

    var isWaiting: Bool {
        gate.withLock { !$0.isEmpty }
    }

    func reading() -> HostTimeReading {
        timer.reading()
    }

    func sleep(for duration: Duration) async throws {
        await withCheckedContinuation { continuation in
            gate.withLock { $0.append(continuation) }
        }
    }

    func release() {
        let waiting = gate.withLock { gate in
            defer { gate = [] }
            return gate
        }
        for continuation in waiting { continuation.resume() }
    }
}

final class FakeCalls: Sendable {
    static let zoom = OngoingCall(
        app: CallApp(name: "Zoom", bundleIdentifier: "us.zoom.xos"), playsSound: true)
    static let unnamed = OngoingCall(app: nil, playsSound: true)

    private let state = OSAllocatedUnfairLock(initialState: (call: OngoingCall?.some(FakeCalls.zoom), lookups: 0))
    let answers = Flag(true)

    var lookups: Int {
        state.withLock { $0.lookups }
    }

    func set(_ call: OngoingCall?) {
        state.withLock { $0.call = call }
    }

    func lookUp() async -> OngoingCall? {
        let call = state.withLock { state in
            state.lookups += 1
            return state.call
        }
        while !answers.isSet { try? await Task.sleep(for: .milliseconds(1)) }
        return call
    }
}

final class FakeSleep: SleepAssertions {
    private struct State {
        var next: UInt32 = 1
        var held: Set<UInt32> = []
        var taken = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var held: Int {
        state.withLock { $0.held.count }
    }

    var taken: Int {
        state.withLock { $0.taken }
    }

    func preventSleep() -> UInt32? {
        state.withLock { state in
            defer { state.next += 1 }
            state.held.insert(state.next)
            state.taken += 1
            return state.next
        }
    }

    func allowSleep(_ assertion: UInt32) {
        _ = state.withLock { $0.held.remove(assertion) }
    }
}

final class Flag: Sendable {
    private let value: OSAllocatedUnfairLock<Bool>

    init(_ value: Bool) {
        self.value = OSAllocatedUnfairLock(initialState: value)
    }

    var isSet: Bool {
        value.withLock { $0 }
    }

    func set(_ newValue: Bool) {
        value.withLock { $0 = newValue }
    }
}
