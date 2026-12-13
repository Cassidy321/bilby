import BilbyCore
import BilbyEngines
import Foundation

struct TranscriptionProblem: Equatable {
    let title: String
    let advice: String
    let label: String

    init(
        _ failure: TranscriptionFailure, status: Int?, engine: Engine, account: Account, uploadSize: Int64,
        retryDate: Date?
    ) {
        let host = account.host
        let destination = AudioRoute.destination(of: account.baseURL)
        let isLocal = destination == .thisMac || destination == .network
        func withCode(_ title: String) -> String {
            status.map { localized("\(title) (error \(String($0)))") } ?? title
        }

        switch failure {
        case .unauthorized:
            title = withCode(localized("Key refused by \(host)"))
            advice = localized("Change the \(account.name) account’s key in Settings, then try again.")
            label = localized("Key refused")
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
            let size = Wording.megabytes(uploadSize)
            advice = localized(
                "\(engine.name) refuses \(size) MB at once. Lower its upload limit in Settings, then try again.")
            label = localized("Upload too large")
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
        case .unreadable:
            title = localized("Unexpected answer from \(host)")
            advice = localized("The server answered, but without a transcript: check the model of \(engine.name).")
            label = localized("Unexpected answer")
        case .local:
            title = localized("Bilby couldn’t prepare the upload")
            advice = localized("Your Mac may be short of space.")
            label = localized("Couldn’t prepare")
        }
    }
}

extension MeetingsModel {
    func problem(of meeting: Meeting) -> TranscriptionProblem? {
        let status = meeting.transcription
        guard status.state == .failed, let failure = status.error, let engine = engines.engine(status.engineID),
            let account = engines.account(for: engine)
        else { return nil }
        return TranscriptionProblem(
            failure, status: status.httpStatus, engine: engine, account: account, uploadSize: meeting.uploadSize,
            retryDate: retryDates[meeting.id])
    }
}
