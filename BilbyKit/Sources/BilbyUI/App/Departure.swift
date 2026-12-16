import AppKit
import BilbyCore
import Foundation

struct QuitQuestion: Equatable {
    let title: String
    let message: String

    init(jobs: Int, importing: Int, isOnlyAssembling: Bool = false) {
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
}

@MainActor
final class Departure {
    enum Answer: Equatable {
        case quitWhenDone
        case quitNow
        case stay
    }

    struct Watch: Equatable {
        let meetings: Set<UUID>
        let refusedImports: Int
    }

    enum State: Equatable {
        case idle
        case asking(Watch)
        case leavingWhenDone(Watch)
        case leaving
    }

    private(set) var state = State.idle
    private let meetings: MeetingsModel
    private let recording: RecordingModel
    private let host: any DepartureHost

    init(meetings: MeetingsModel, recording: RecordingModel, host: any DepartureHost) {
        self.meetings = meetings
        self.recording = recording
        self.host = host
        meetings.workChanged = { [weak self] in self?.workChanged() }
    }

    func shouldTerminate(isSystemQuit: Bool) -> NSApplication.TerminateReply {
        if isSystemQuit {
            let wasAsking = if case .asking = state { true } else { false }
            state = .idle
            if wasAsking { host.dismissQuestion() }
            meetings.stopAll()
            return .terminateNow
        }
        guard !meetings.jobs.isEmpty else { return .terminateNow }
        if case .asking = state { return .terminateCancel }
        state = .asking(Watch(meetings: Set(meetings.jobs.keys), refusedImports: meetings.refusedImports.count))
        let asked = meetings.jobs.values.filter { !$0.isOnlyAssembling }
        let question = QuitQuestion(
            jobs: asked.count, importing: asked.filter(\.isImporting).count, isOnlyAssembling: asked.isEmpty)
        host.ask(question) { [weak self] answer in
            self?.answer(answer)
        }
        return .terminateCancel
    }

    func answer(_ answer: Answer) {
        guard case .asking(let watch) = state else { return }
        switch answer {
        case .stay:
            state = .idle
        case .quitNow:
            state = .idle
            meetings.stopAll()
            host.terminate()
        case .quitWhenDone:
            state = .leavingWhenDone(watch)
            recording.stopForQuitting()
            host.hide()
            workChanged()
        }
    }

    func cameBack() {
        switch state {
        case .leavingWhenDone, .leaving: state = .idle
        case .idle, .asking: break
        }
    }

    private func workChanged() {
        guard !meetings.isBusy else { return }
        switch state {
        case .idle, .leaving:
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
