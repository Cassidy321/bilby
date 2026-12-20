import Foundation

enum UpdateText {
    enum Mark: Equatable {
        case progress
        case warning
        case failure
    }

    enum Action: Equatable {
        case check
        case installAndRelaunch
        case relaunchNow
        case retry
    }

    struct Status: Equatable {
        let sentence: String
        var mark: Mark?
        var action: Action?
    }

    static func line(_ stage: UpdateStage, offer: UpdateOffer) -> String? {
        switch stage {
        case .available: localized("Update \(offer.version)")
        case .downloading(let share): localized("Update · \(Wording.percent(share))")
        case .verifying: localized("Verifying…")
        case .ready: localized("Update Ready")
        case .failed: localized("Update Stopped")
        case .idle, .checking, .upToDate, .cantCheck, .installsOnQuit: nil
        }
    }

    static func heading(_ offer: UpdateOffer) -> String {
        guard !offer.isSecurityFix else { return localized("Fixes a security flaw") }
        guard let size = offer.size, size > 0 else { return "Bilby \(offer.version)" }
        return "Bilby \(offer.version) · \(localized("\(Wording.megabytes(size)) MB"))"
    }

    static func reason(_ problem: UpdateProblem) -> String {
        switch problem {
        case .connection: localized("The connection was lost")
        case .signature: localized("The signature was rejected")
        }
    }

    static func whatsNew(_ offer: UpdateOffer) -> String {
        localized("What’s New in \(offer.version) ↗")
    }

    static func status(
        _ stage: UpdateStage, offer: UpdateOffer?, lastCheck: Date?, now: Date = .now
    ) -> Status {
        let version = offer?.version ?? ""
        switch stage {
        case .idle, .upToDate:
            guard let lastCheck else { return Status(sentence: localized("Not checked yet"), action: .check) }
            return Status(sentence: checked(lastCheck, now: now), action: .check)
        case .checking:
            return Status(sentence: localized("Checking…"), mark: .progress)
        case .available:
            return Status(sentence: localized("\(version) is available"), action: .installAndRelaunch)
        case .downloading(let share):
            return Status(
                sentence: localized("Downloading \(version) · \(Wording.percent(share))"), mark: .progress)
        case .verifying:
            return Status(sentence: localized("Verifying…"), mark: .progress)
        case .ready:
            return Status(sentence: localized("\(version) is ready"), action: .installAndRelaunch)
        case .installsOnQuit:
            return Status(sentence: localized("\(version) will install when you quit"), action: .relaunchNow)
        case .failed(.connection):
            return Status(
                sentence: localized("\(version) couldn’t be installed. The connection was lost."), mark: .failure,
                action: .retry)
        case .failed(.signature):
            return Status(
                sentence: localized("\(version) couldn’t be installed. Its signature was rejected."), mark: .failure,
                action: .retry)
        case .cantCheck(let problem):
            return status(problem)
        }
    }

    private static func status(_ problem: CheckProblem) -> Status {
        switch problem {
        case .offline:
            Status(
                sentence: localized("Couldn’t check: your Mac isn’t connected to the internet."), mark: .failure,
                action: .retry)
        case .server(let host, let code?):
            Status(
                sentence: localized("Couldn’t check: \(host) isn’t responding (error \(String(code)))."),
                mark: .failure, action: .retry)
        case .server(let host, nil):
            Status(sentence: localized("Couldn’t check: \(host) isn’t responding."), mark: .failure, action: .retry)
        case .diskImage:
            Status(
                sentence: localized(
                    "Bilby is running from the disk image. Drag it to the Applications folder to get updates."),
                mark: .warning, action: .check)
        case .systemTooOld(let version, let required, let current):
            Status(
                sentence: localized(
                    "\(version) requires macOS \(required) and your Mac has \(current). Your version keeps working."),
                mark: .warning, action: .check)
        }
    }

    static func checked(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return localized("Up to date, checked just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = Wording.locale
        return localized("Up to date, checked \(formatter.localizedString(for: date, relativeTo: now))")
    }

    static func title(of action: Action) -> String {
        switch action {
        case .check: localized("Check")
        case .installAndRelaunch: localized("Install and Relaunch")
        case .relaunchNow: localized("Relaunch Now")
        case .retry: localized("Try Again")
        }
    }
}
