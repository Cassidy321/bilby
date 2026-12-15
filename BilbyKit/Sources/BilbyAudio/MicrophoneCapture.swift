import BilbyCore
import BilbyStorage
import Foundation

public enum MicrophoneState: Hashable, Sendable {
    case starting
    case recording
    case interrupted(since: TimeInterval)
    case lost(since: TimeInterval)
    case muted(since: TimeInterval)
    case stopped
}

enum MicrophoneCommand: Sendable {
    case start
    case mute
    case unmute
    case stop
}

final class MicrophoneCapture: Sendable {
    let states: AsyncStream<MicrophoneState>
    let levels: AsyncStream<Float>
    private let mailbox: AsyncStream<MicrophoneMachine.Event>.Continuation
    private let timer: any RecordingTimer

    init(
        source: any MicrophoneSource, timer: any RecordingTimer, store: MeetingStore, meeting: UUID,
        clock: RecordingClock
    ) {
        let (events, mailbox) = AsyncStream.makeStream(of: MicrophoneMachine.Event.self)
        let (states, stateContinuation) = AsyncStream.makeStream(of: MicrophoneState.self)
        let (levels, levelContinuation) = AsyncStream.makeStream(of: Float.self, bufferingPolicy: .bufferingNewest(1))
        self.states = states
        self.levels = levels
        self.mailbox = mailbox
        self.timer = timer
        Task {
            let machine = MicrophoneMachine(
                source: source, timer: timer, store: store, meeting: meeting, clock: clock, mailbox: mailbox,
                states: stateContinuation, levels: levelContinuation)
            for await event in events {
                await machine.handle(event)
            }
        }
    }

    deinit {
        mailbox.yield(.command(.stop, timer.reading(), nil))
    }

    func start() async {
        await send(.start)
    }

    func mute() async {
        await send(.mute)
    }

    func unmute() async {
        await send(.unmute)
    }

    func stop() async {
        await send(.stop)
    }

    func stop(at reading: HostTimeReading) async {
        await send(.stop, at: reading)
    }

    private func send(_ command: MicrophoneCommand, at reading: HostTimeReading? = nil) async {
        await withCheckedContinuation { done in
            if case .terminated = mailbox.yield(.command(command, reading ?? timer.reading(), done)) { done.resume() }
        }
    }
}
