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

public final class MicrophoneCapture: Sendable {
    public let states: AsyncStream<MicrophoneState>
    public let levels: AsyncStream<Float>
    private let mailbox: AsyncStream<MicrophoneMachine.Event>.Continuation
    private let timer: any MicrophoneTimer

    public convenience init(store: MeetingStore, meeting: UUID, clock: RecordingClock) {
        self.init(
            source: EngineMicrophone(), timer: HostMicrophoneTimer(), store: store, meeting: meeting, clock: clock)
    }

    init(
        source: any MicrophoneSource, timer: any MicrophoneTimer, store: MeetingStore, meeting: UUID,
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

    public static func requestAccess() async -> Bool {
        await EngineMicrophone.requestAccess()
    }

    public func start() async {
        await send(.start)
    }

    public func mute() async {
        await send(.mute)
    }

    public func unmute() async {
        await send(.unmute)
    }

    public func stop() async {
        await send(.stop)
    }

    private func send(_ command: MicrophoneCommand) async {
        await withCheckedContinuation { done in
            if case .terminated = mailbox.yield(.command(command, timer.reading(), done)) { done.resume() }
        }
    }
}
