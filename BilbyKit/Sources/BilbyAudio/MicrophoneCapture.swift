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

struct MicrophoneReport: Hashable, Sendable {
    var state: MicrophoneState
    var microphone: String?
}

enum MicrophoneCommand: Sendable {
    case start
    case mute
    case unmute
    case stop
}

final class MicrophoneCapture: Sendable {
    let reports: AsyncStream<MicrophoneReport>
    let levels: AsyncStream<Float>
    private let mailbox: AsyncStream<MicrophoneMachine.Event>.Continuation
    private let timer: any RecordingTimer

    init(
        source: any MicrophoneSource, timer: any RecordingTimer, store: MeetingStore, meeting: UUID,
        clock: RecordingClock
    ) {
        let (events, mailbox) = AsyncStream.makeStream(of: MicrophoneMachine.Event.self)
        let (reports, reportContinuation) = AsyncStream.makeStream(of: MicrophoneReport.self)
        let (levels, levelContinuation) = AsyncStream.makeStream(of: Float.self, bufferingPolicy: .bufferingNewest(1))
        self.reports = reports
        self.levels = levels
        self.mailbox = mailbox
        self.timer = timer
        Task {
            let machine = MicrophoneMachine(
                source: source, timer: timer, store: store, meeting: meeting, clock: clock, mailbox: mailbox,
                reports: reportContinuation, levels: levelContinuation)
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

    func mute(at reading: HostTimeReading? = nil) {
        mailbox.yield(.command(.mute, reading ?? timer.reading(), nil))
    }

    func unmute(at reading: HostTimeReading? = nil) {
        mailbox.yield(.command(.unmute, reading ?? timer.reading(), nil))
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
