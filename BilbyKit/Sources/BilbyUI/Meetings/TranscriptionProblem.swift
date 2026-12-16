import BilbyCore
import BilbyEngines
import Foundation

struct TranscriptionProblem: Equatable {
    static let safeUploadLimit = 25_000_000

    let title: String
    let advice: String
    let label: String
    let failure: TranscriptionFailure
    let host: String
    var fix: StatusCard.Action?
    var canRetry = true
    var keepsAudio = true

    var isWarning: Bool { failure == .noSpeech }

    init(
        _ failure: TranscriptionFailure, status: Int?, engine: Engine, account: Account, uploadSize: Int64?,
        retryDate: Date?
    ) {
        self.failure = failure
        let host = account.host
        self.host = host
        let destination = AudioRoute.destination(of: account.baseURL)
        let isLocal = destination == .thisMac || destination == .network
        func withCode(_ title: String) -> String {
            status.map { localized("\(title) (error \(String($0)))") } ?? title
        }

        switch failure {
        case .unauthorized:
            title = withCode(localized("Key refused by \(host)"))
            advice = localized(
                "Save a new key for the \(account.name) account, and Bilby starts the transcription again.")
            label = localized("Key refused")
            fix = .changeKey
        case .offline where isLocal:
            title = localized("\(engine.name) isn’t responding (\(host))")
            advice =
                destination == .thisMac
                ? localized("Check that the server is running.")
                : localized("Check that the server is on, and on the same network as your Mac.")
            label = localized("Server not responding")
        case .offline:
            title = localized("No connection to \(host)")
            advice = localized("Check your connection, then try again.")
            label = localized("Connection lost")
        case .timedOut:
            title = localized("\(host) didn’t answer in time")
            advice = localized("Try again later, or change engines.")
            label = localized("No answer")
        case .server:
            title = withCode(localized("\(host) has a problem"))
            advice = localized("Try again later, or change engines.")
            label = localized("Service down")
        case .rateLimited:
            title = withCode(localized("Too many requests to \(host)"))
            advice =
                retryDate.map { localized("\(account.name) asks to wait until \(Wording.time($0)).") }
                ?? localized("Try again in a moment.")
            label = localized("Too many requests")
        case .tooLarge:
            title = withCode(localized("Upload too large for \(host)"))
            let refused = uploadSize.map { Wording.megabytes(min($0, engine.uploadLimit.map(Int64.init) ?? $0)) }
            if let smaller = Self.smallerLimit(than: engine.uploadLimit) {
                let limit = Wording.megabytes(Int64(smaller))
                advice =
                    refused.map {
                        localized(
                            "\(engine.name) refuses \($0) MB at once. With a \(limit) MB limit, Bilby cuts the audio at silences, this time and the next ones."
                        )
                    }
                    ?? localized(
                        "\(engine.name) refuses an upload this large. With a \(limit) MB limit, Bilby cuts the audio at silences, this time and the next ones."
                    )
                fix = .limitAndRetry(smaller)
            } else {
                advice =
                    refused.map { localized("\(engine.name) refuses even \($0) MB at once. Lower its upload limit.") }
                    ?? localized("\(engine.name) refuses even this upload. Lower its upload limit.")
                fix = .editEngine
            }
            label = localized("Upload too large")
            canRetry = false
        case .rejected:
            title =
                status == nil
                ? localized("Bilby refused the connection to \(host): it isn’t secure")
                : withCode(localized("\(host) refused the request"))
            advice =
                status == nil
                ? localized("Bilby only sends your audio and your key over a secure connection.")
                : localized("Check the model and the parameters of \(engine.name).")
            label = status == nil ? localized("Connection not secure") : localized("Request refused")
            fix = status == nil ? nil : .editEngine
        case .unreadable:
            title = localized("Unexpected answer from \(host)")
            advice = localized("The server answered, but without a transcript: check the model of \(engine.name).")
            label = localized("Unexpected answer")
            fix = .editEngine
        case .local:
            (title, advice, label) = Self.notPrepared
        case .audioUnreadable:
            (title, advice, label) = Self.unreadableAudio
            fix = .showInFinder
            keepsAudio = false
        case .alreadyRunning:
            title = localized("This meeting is already being transcribed")
            advice = localized("Wait for the transcription in progress to end.")
            label = localized("Already in progress")
        case .noSpeech:
            title = localized("Nothing to transcribe")
            advice = localized("No speech was found, on your side or in the call.")
            label = title
            fix = .showInFinder
        }
    }

    private static var notPrepared: (title: String, advice: String, label: String) {
        (
            localized("Bilby couldn’t prepare the upload"), localized("Your Mac may be short of space."),
            localized("Couldn’t prepare")
        )
    }

    private static var unreadableAudio: (title: String, advice: String, label: String) {
        (
            localized("Bilby can’t read the audio of this meeting"),
            localized("Its file is damaged, or no longer in the meeting’s folder."), localized("Audio unreadable")
        )
    }

    init(ofRecording failure: TranscriptionFailure) {
        self.failure = failure
        host = ""
        switch failure {
        case .noSpeech:
            title = localized("Nothing to transcribe")
            advice = localized("No sound was recorded, on your side or in the call. You can delete this meeting.")
            label = title
            fix = .showInFinder
            canRetry = false
            keepsAudio = false
        case .audioUnreadable:
            (title, advice, label) = Self.unreadableAudio
            fix = .showInFinder
            keepsAudio = false
        default:
            (title, advice, label) = Self.notPrepared
        }
    }

    static func smallerLimit(than limit: Int?) -> Int? {
        guard let limit, limit <= safeUploadLimit else { return safeUploadLimit }
        let halved = limit / 2 / 1_000_000 * 1_000_000
        return halved >= 1_000_000 ? halved : nil
    }

    var stopped: String {
        failure == .unauthorized
            ? localized("Transcription stopped: key refused by \(host)")
            : localized("Transcription stopped: \(Wording.uncapitalized(label))")
    }
}

extension MeetingsModel {
    func problem(of meeting: Meeting) -> TranscriptionProblem? {
        let status = meeting.transcription
        guard status.state == .failed, let failure = status.error else { return nil }
        if meeting.needsAssembly { return TranscriptionProblem(ofRecording: failure) }
        guard let engine = engines.engine(status.engineID), let account = engines.account(for: engine) else {
            return nil
        }
        return TranscriptionProblem(
            failure, status: status.httpStatus, engine: engine, account: account,
            uploadSize: meeting.origin.kind == .imported ? meeting.uploadSize : nil,
            retryDate: retryDates[meeting.id])
    }
}
