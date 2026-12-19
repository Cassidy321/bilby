import AppKit
import BilbyCore
import Foundation

struct QuitQuestion: Equatable {
    struct Choice: Equatable {
        let title: String
        let answer: Departure.Answer
    }

    let title: String
    let message: String
    let choices: [Choice]

    init(recordedFor length: TimeInterval, isInCall: Bool) {
        let length = Wording.audioLength(length)
        title = localized("Stop the recording to quit?")
        message =
            isInCall
            ? localized(
                "The call has been recording for \(length). If you quit, the audio is kept: you’ll start its transcription the next time you open Bilby."
            )
            : localized(
                "Bilby has been recording for \(length). If you quit, the audio is kept: you’ll start its transcription the next time you open Bilby."
            )
        choices = [
            Choice(title: localized("Continue Recording"), answer: .stay),
            Choice(title: localized("Stop and Quit"), answer: .stopAndQuit),
        ]
    }

    init(jobs: Int, importing: Int, isOnlyAssembling: Bool = false) {
        choices = [
            Choice(title: localized("Quit When Done"), answer: .quitWhenDone),
            Choice(title: localized("Quit Now"), answer: .quitNow),
            Choice(title: localized("Don’t Quit"), answer: .stay),
        ]
        guard !isOnlyAssembling else {
            title = localized("Quit while the audio is being prepared?")
            message = localized(
                "Bilby can finish in the background, then close. If you quit now, the audio is kept and Bilby starts again the next time it opens."
            )
            return
        }
        let isOne = jobs <= 1
        title = isOne ? localized("Quit during the transcription?") : localized("Quit during \(jobs) transcriptions?")
        let finish =
            isOne
            ? localized("Bilby can finish it in the background, then close.")
            : localized("Bilby can finish them in the background, then close.")
        let now =
            switch importing {
            case 0:
                isOne
                    ? localized("If you quit now, the audio is kept and you can start it again.")
                    : localized("If you quit now, the audio is kept and you can start them again.")
            case 1: localized("If you quit now, the import in progress will have to be done again.")
            default: localized("If you quit now, the imports in progress will have to be done again.")
            }
        message = "\(finish) \(now)"
    }
}

@MainActor
protocol DepartureHost: AnyObject {
    func ask(_ question: QuitQuestion, answer: @escaping @MainActor (Departure.Answer) -> Void)
    func dismissQuestion()
    func hide()
    func show()
    func terminate()
    func finishTerminating(_ quits: Bool)
}

@MainActor
final class Departure {
    enum Answer: Equatable {
        case quitWhenDone
        case quitNow
        case stopAndQuit
        case stay
    }

    struct Watch: Equatable {
        let meetings: Set<UUID>
        let refusedImports: Int
    }

    enum State: Equatable {
        case idle
        case asking(Watch)
        case askingToStop
        case stoppingRecording(quitsAfter: Bool, since: ContinuousClock.Instant)
        case leavingWhenDone(Watch)
        case leaving
        case savingNames
    }

    static let patience = Duration.seconds(2)

    private(set) var state = State.idle
    private let meetings: MeetingsModel
    private let recording: RecordingModel
    private let host: any DepartureHost
    private let now: @Sendable () -> ContinuousClock.Instant

    init(
        meetings: MeetingsModel, recording: RecordingModel, host: any DepartureHost,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.now = now
        self.meetings = meetings
        self.recording = recording
        self.host = host
        meetings.workChanged = { [weak self] in self?.workChanged() }
    }

    func shouldTerminate(isSystemQuit: Bool) -> NSApplication.TerminateReply {
        meetings.finishTyping()
        if isSystemQuit {
            let wasAsking =
                switch state {
                case .asking, .askingToStop: true
                case .idle, .stoppingRecording, .leavingWhenDone, .leaving, .savingNames: false
                }
            state = .idle
            if wasAsking { host.dismissQuestion() }
            meetings.stopAll()
            guard meetings.hasUnsavedNames else { return .terminateNow }
            Task {
                _ = await meetings.saveAllNames()
                host.finishTerminating(true)
            }
            return .terminateLater
        }
        switch state {
        case .asking, .askingToStop, .savingNames: return .terminateCancel
        case .idle, .stoppingRecording, .leavingWhenDone, .leaving: break
        }
        if meetings.hasUnsavedNames {
            saveNamesBeforeLeaving()
            return .terminateCancel
        }
        if case .stoppingRecording(_, let since) = state {
            return since.duration(to: now()) < Self.patience ? .terminateCancel : .terminateNow
        }
        if let current = recording.current {
            askToStop(current)
            return .terminateCancel
        }
        guard !meetings.jobs.isEmpty else { return .terminateNow }
        askAboutJobs()
        return .terminateCancel
    }

    private func saveNamesBeforeLeaving() {
        let before = state
        state = .savingNames
        Task {
            let failed = await meetings.saveAllNames()
            guard state == .savingNames else { return }
            guard let failed else {
                state = before
                return host.terminate()
            }
            state = .idle
            host.show()
            meetings.reveal(failed)
            let title = meetings.meeting(failed)?.title ?? ""
            meetings.failure =
                meetings.hasUnsavedCorrections(failed)
                ? localized("Bilby didn’t quit: the corrections of “\(title)” couldn’t be saved.")
                : localized("Bilby didn’t quit: the voice names of “\(title)” couldn’t be saved.")
        }
    }

    private func askToStop(_ current: OngoingRecording) {
        guard !current.isStopping else {
            state = .stoppingRecording(quitsAfter: false, since: now())
            return
        }
        state = .askingToStop
        ask(QuitQuestion(recordedFor: Double(current.seconds), isInCall: current.call != .none))
    }

    private func askAboutJobs() {
        state = .asking(Watch(meetings: Set(meetings.jobs.keys), refusedImports: meetings.refusedImports.count))
        let asked = meetings.jobs.values.filter { !$0.isOnlyAssembling }
        ask(
            QuitQuestion(
                jobs: asked.count, importing: asked.filter(\.isImporting).count, isOnlyAssembling: asked.isEmpty))
    }

    private func ask(_ question: QuitQuestion) {
        host.ask(question) { [weak self] answer in
            self?.answer(answer)
        }
    }

    func answer(_ answer: Answer) {
        switch (state, answer) {
        case (.asking, .stay), (.askingToStop, .stay):
            state = .idle
        case (.asking, .quitNow):
            state = .idle
            meetings.stopAll()
            host.terminate()
        case (.asking(let watch), .quitWhenDone):
            state = .leavingWhenDone(watch)
            if recording.canStop { recording.stopForQuitting() }
            host.hide()
            workChanged()
        case (.askingToStop, .stopAndQuit):
            state = .stoppingRecording(quitsAfter: true, since: now())
            recording.stopForQuitting()
        default:
            break
        }
    }

    func cameBack() {
        switch state {
        case .leavingWhenDone, .leaving: state = .idle
        case .idle, .asking, .askingToStop, .stoppingRecording, .savingNames: break
        }
    }

    private func recordingEnded() {
        switch state {
        case .askingToStop:
            state = .idle
            host.dismissQuestion()
            guard !meetings.jobs.isEmpty else { return }
        case .stoppingRecording(let quitsAfter, _):
            if quitsAfter, meetings.jobs.values.allSatisfy(\.isOnlyAssembling) { meetings.stopAll() }
        case .idle, .asking, .leavingWhenDone, .leaving, .savingNames:
            return
        }
        if meetings.jobs.isEmpty { leave() } else { askAboutJobs() }
    }

    private func workChanged() {
        if recording.current == nil { recordingEnded() }
        guard !meetings.isBusy else { return }
        switch state {
        case .idle, .leaving, .askingToStop, .stoppingRecording, .savingNames:
            return
        case .asking(let watch):
            state = .idle
            host.dismissQuestion()
            if let failed = failedMeeting(in: watch) {
                meetings.reveal(failed)
            } else if !importWasRefused(since: watch) {
                leave()
            }
        case .leavingWhenDone(let watch):
            guard !importWasRefused(since: watch) else {
                state = .idle
                host.show()
                return
            }
            if let failed = failedMeeting(in: watch) { meetings.showAtNextLaunch(failed) }
            leave()
        }
    }

    private func failedMeeting(in watch: Watch) -> UUID? {
        meetings.meetings.first { watch.meetings.contains($0.id) && $0.transcription.state == .failed }?.id
    }

    private func importWasRefused(since watch: Watch) -> Bool {
        meetings.refusedImports.count > watch.refusedImports
    }

    private func leave() {
        state = .leaving
        Task {
            await meetings.notices.waitForPosts()
            guard state == .leaving, !meetings.isBusy else { return }
            host.terminate()
        }
    }
}
