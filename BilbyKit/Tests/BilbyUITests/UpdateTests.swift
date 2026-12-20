import Foundation
import Testing

@testable import BilbyUI

@MainActor
private final class Checker: UpdateChecker {
    var checks = 0
    var backgroundChecks = 0

    func checkForUpdates() { checks += 1 }
    func checkInBackground() { backgroundChecks += 1 }
}

@MainActor
private final class Replies {
    var choices: [UpdateChoice] = []
    var reply: UpdateModel.Reply { { self.choices.append($0) } }
}

@MainActor
private struct Session {
    let model: UpdateModel
    let checker = Checker()
    let found = Replies()
    let ready = Replies()
    var isClear: Bool { gate.isClear }
    private let gate: Gate

    final class Gate {
        var isClear = true
    }

    init(clear: Bool = true) {
        let gate = Gate()
        gate.isClear = clear
        self.gate = gate
        model = UpdateModel(
            installedVersion: "0.1.0", problemReport: URL(string: "https://example.com/report")
        ) { gate.isClear }
        model.checker = checker
    }

    func open(_ clear: Bool) { gate.isClear = clear }

    func find(_ stage: FoundStage = .notDownloaded, security: Bool = false, at date: Date = .now) {
        model.found(UpdateSession.offer(security: security), stage: stage, now: date, reply: found.reply)
    }
}

private enum UpdateSession {
    static func offer(security: Bool = false) -> UpdateOffer {
        UpdateOffer(
            version: "0.2.0", size: 14_200_000, isSecurityFix: security,
            notes: URL(string: "https://example.com/releases/0.2.0"))
    }
}

@MainActor
struct UpdateModelTests {
    @Test func aFoundUpdateWaitsForAChoiceAndShowsTheLine() {
        let session = Session()
        session.find()
        #expect(session.model.stage == .available)
        #expect(session.model.showsLine)
        #expect(session.found.choices.isEmpty)
    }

    @Test func installAndRelaunchDownloadsVerifiesThenRelaunches() {
        let session = Session()
        session.find()
        session.model.installAndRelaunch()
        #expect(session.found.choices == [.install])
        #expect(session.model.stage == .downloading(0))
        session.model.downloadStarted {}
        session.model.expect(100)
        session.model.received(37)
        #expect(session.model.stage == .downloading(0.37))
        session.model.verifying()
        #expect(session.model.stage == .verifying)
        session.model.ready(reply: session.ready.reply)
        #expect(session.ready.choices == [.install])
    }

    @Test func theProgressFallsBackOnTheSizeOfTheAppcast() {
        let session = Session()
        session.find()
        session.model.installAndRelaunch()
        session.model.downloadStarted {}
        session.model.received(7_100_000)
        #expect(session.model.stage == .downloading(0.5))
    }

    @Test func anOpenDialogKeepsTheUpdateReadyInsteadOfRelaunching() {
        let session = Session(clear: false)
        session.find()
        session.model.installAndRelaunch()
        session.model.verifying()
        session.model.ready(reply: session.ready.reply)
        #expect(session.ready.choices.isEmpty)
        #expect(session.model.stage == .ready)
        #expect(session.model.showsLine)
        session.model.installAndRelaunch()
        #expect(session.ready.choices.isEmpty)
        session.open(true)
        session.model.installAndRelaunch()
        #expect(session.ready.choices == [.install])
    }

    @Test func installOnQuitDownloadsThenWaitsForTheQuitWithoutALine() {
        let session = Session()
        session.find()
        session.model.installOnQuit()
        #expect(session.found.choices == [.install])
        session.model.verifying()
        session.model.ready(reply: session.ready.reply)
        #expect(session.ready.choices == [.dismiss])
        #expect(session.model.stage == .installsOnQuit)
        #expect(!session.model.showsLine)
        session.model.dismissed()
        #expect(session.model.stage == .installsOnQuit)
    }

    @Test func relaunchNowResumesTheInstallationWaitingForTheQuit() {
        let session = Session()
        session.find(.downloaded)
        session.model.installOnQuit()
        session.model.ready(reply: session.ready.reply)
        session.model.dismissed()
        session.model.relaunchNow()
        #expect(session.checker.checks == 1)
        let resumed = Replies()
        session.model.found(UpdateSession.offer(), stage: .installing, reply: resumed.reply)
        #expect(resumed.choices == [.install])
    }

    @Test func installOnQuitNeverRelaunchesAnUpdateAlreadyInstalling() {
        let session = Session()
        session.find(.installing)
        #expect(session.model.stage == .ready)
        session.model.installOnQuit()
        #expect(session.found.choices == [.dismiss])
        #expect(session.model.stage == .installsOnQuit)
    }

    @Test func anUpdateDownloadedInTheBackgroundStartsReady() {
        let session = Session()
        session.find(.downloaded)
        #expect(session.model.stage == .ready)
        session.model.installAndRelaunch()
        #expect(session.found.choices == [.install])
    }

    @Test func cancellingTheDownloadKeepsTheLineAndAsksSparkleAgainOnTheNextClick() {
        let session = Session()
        var cancelled = false
        session.find()
        session.model.installAndRelaunch()
        session.model.downloadStarted { cancelled = true }
        session.model.cancel()
        #expect(cancelled)
        #expect(session.model.stage == .available)
        session.model.dismissed()
        #expect(session.model.stage == .available)
        #expect(session.model.showsLine)
        session.model.installAndRelaunch()
        #expect(session.checker.checks == 1)
        #expect(session.model.stage == .downloading(0))
        let again = Replies()
        session.model.found(UpdateSession.offer(), stage: .notDownloaded, reply: again.reply)
        #expect(again.choices == [.install])
    }

    @Test func anUpdateSparkleDropsOnItsOwnKeepsTheLine() {
        let session = Session()
        session.find()
        session.model.installAndRelaunch()
        session.model.downloadStarted {}
        session.model.dismissed()
        #expect(session.model.stage == .available)
        #expect(session.model.offer == UpdateSession.offer())
        #expect(session.model.showsLine)
    }

    @Test func aLostConnectionStopsTheUpdateAndTryAgainStartsOver() {
        let session = Session()
        session.find()
        session.model.installAndRelaunch()
        session.model.downloadStarted {}
        session.model.failed(Self.failure(URLError(.networkConnectionLost)))
        session.model.dismissed()
        #expect(session.model.stage == .failed(.connection))
        #expect(session.model.showsLine)
        session.model.retry()
        #expect(session.checker.checks == 1)
        let again = Replies()
        session.model.found(UpdateSession.offer(), stage: .notDownloaded, reply: again.reply)
        #expect(again.choices == [.install])
    }

    @Test func aRejectedSignatureStopsTheUpdate() {
        let session = Session()
        session.find()
        session.model.installAndRelaunch()
        session.model.verifying()
        let validation = NSError(domain: "SUSparkleErrorDomain", code: 3002)
        let installation = NSError(
            domain: "SUSparkleErrorDomain", code: 4005, userInfo: [NSUnderlyingErrorKey: validation])
        session.model.failed(Self.failure(installation))
        #expect(session.model.stage == .failed(.signature))
    }

    @Test func checkingShowsTheAnswerInSettingsWithoutALine() {
        let session = Session()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        session.model.check()
        #expect(session.checker.checks == 1)
        #expect(session.model.stage == .checking)
        session.model.checkStarted()
        session.model.notFound(.latest, now: now)
        #expect(session.model.stage == .upToDate)
        #expect(session.model.lastCheck == now)
        #expect(!session.model.showsLine)
    }

    @Test func aFailedCheckSaysWhyWithoutALine() {
        let session = Session()
        session.model.check()
        session.model.failed(Self.failure(URLError(.notConnectedToInternet)))
        #expect(session.model.stage == .cantCheck(.offline))
        #expect(!session.model.showsLine)
        session.model.retry()
        #expect(session.checker.checks == 2)
        #expect(session.model.stage == .checking)
    }

    @Test func aMacTooOldForTheNextVersionKeepsItsVersion() {
        let session = Session()
        session.model.check()
        session.model.notFound(.systemTooOld(version: "0.3.0", required: "15", current: "14.6"))
        #expect(session.model.stage == .cantCheck(.systemTooOld(version: "0.3.0", required: "15", current: "14.6")))
    }

    @Test func aCancelledCheckGoesBackToRest() {
        let session = Session()
        session.model.check()
        session.model.dismissed()
        #expect(session.model.stage == .idle)
    }

    @Test func checkingAgainLeavesAKnownUpdateAlone() {
        let session = Session()
        session.find()
        session.model.check()
        session.model.checkStarted()
        #expect(session.checker.checks == 0)
        #expect(session.model.stage == .available)
    }

    @Test func aChoiceWaitingADayIsDroppedSoSparkleLooksForANewerVersion() {
        let session = Session()
        let found = Date(timeIntervalSince1970: 1_800_000_000)
        session.find(at: found)
        session.model.refreshIfStale(now: found.addingTimeInterval(UpdateModel.staleAfter - 60))
        #expect(session.found.choices.isEmpty)
        session.model.refreshIfStale(now: found.addingTimeInterval(UpdateModel.staleAfter))
        #expect(session.found.choices == [.dismiss])
        #expect(session.checker.backgroundChecks == 0)
        session.model.dismissed()
        #expect(session.checker.backgroundChecks == 1)
        #expect(session.model.stage == .available)
        #expect(session.model.showsLine)
        let newer = UpdateOffer(version: "0.2.1", size: nil, isSecurityFix: true, notes: nil)
        session.model.found(newer, stage: .notDownloaded, reply: session.found.reply)
        #expect(session.model.offer == newer)
    }

    @Test func aRefusedQuitKeepsTheUpdateReadyAndRelaunchAsksAgain() {
        let session = Session()
        var retries = 0
        session.find()
        session.model.installAndRelaunch()
        session.model.ready(reply: session.ready.reply)
        session.model.installing { retries += 1 }
        #expect(session.model.stage == .ready)
        session.model.installAndRelaunch()
        #expect(retries == 1)
        session.model.installOnQuit()
        #expect(session.model.stage == .installsOnQuit)
    }

    @Test func aVersionPulledFromTheAppcastRemovesTheLine() {
        let session = Session()
        session.find()
        session.model.cancel()
        session.model.refreshIfStale()
        session.model.dismissed()
        session.model.installAndRelaunch()
        session.model.notFound(.latest)
        #expect(session.model.offer == nil)
        #expect(!session.model.showsLine)
    }

    private static func failure(_ error: any Error) -> UpdateFailure {
        UpdateFailure(error, sparkleDomain: "SUSparkleErrorDomain", feedHost: "example.github.io")
    }
}

struct UpdateFailureTests {
    private func failure(_ error: NSError) -> UpdateFailure {
        UpdateFailure(error, sparkleDomain: "SUSparkleErrorDomain", feedHost: "example.github.io")
    }

    private func download(_ underlying: NSError) -> NSError {
        NSError(domain: "SUSparkleErrorDomain", code: 2001, userInfo: [NSUnderlyingErrorKey: underlying])
    }

    @Test func noConnectionMeansTheMacIsOffline() {
        let failure = failure(download(URLError(.notConnectedToInternet) as NSError))
        #expect(failure.checkProblem == .offline)
        #expect(failure.problem == .connection)
    }

    @Test func aServerErrorKeepsItsCode() {
        let status = NSError(
            domain: "SUSparkleErrorDomain", code: 2001,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "A network error occurred while downloading https://example.github.io/appcast.xml. service unavailable (503)"
            ])
        #expect(failure(download(status)).checkProblem == .server(host: "example.github.io", code: 503))
    }

    @Test func aTimeoutSaysTheServerIsNotResponding() {
        #expect(
            failure(download(URLError(.timedOut) as NSError)).checkProblem
                == .server(host: "example.github.io", code: nil))
    }

    @Test(arguments: [1003, 1005])
    func runningFromTheDiskImageAsksToMoveBilby(code: Int) {
        #expect(failure(NSError(domain: "SUSparkleErrorDomain", code: code)).checkProblem == .diskImage)
    }

    @Test(arguments: [3001, 3002])
    func aBadSignatureIsRejected(code: Int) {
        let error = NSError(
            domain: "SUSparkleErrorDomain", code: 4005,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "SUSparkleErrorDomain", code: code)])
        #expect(failure(error).problem == .signature)
    }

    @Test func anotherDomainWithTheSameCodeIsNotASignatureProblem() {
        #expect(failure(NSError(domain: NSCocoaErrorDomain, code: 3001)).problem == .connection)
    }
}

@MainActor
struct UpdateMenuTests {
    private func titles(_ entries: [MenuEntry]) -> [String] {
        entries.map { entry in
            switch entry {
            case .header(let title): "# \(title)"
            case .separator: "—"
            case .item(let item): item.title
            }
        }
    }

    private let heading = "# Bilby 0.2.0 · \(localized("\(Wording.megabytes(14_200_000)) MB"))"

    @Test func anAvailableUpdateOffersBothWaysToInstall() {
        let session = Session()
        session.find()
        #expect(
            titles(UpdateMenu.entries(session.model) { _ in })
                == [
                    heading, localized("Install and Relaunch"), localized("Install on Quit"), "—",
                    localized("What’s New in \("0.2.0") ↗"),
                ])
    }

    @Test(arguments: ["file:///Applications/Calculator.app", "http://example.com/notes", "x-other-app://open"])
    func onlyAnHTTPSPageIsOfferedAsTheNews(link: String) {
        let offer = UpdateOffer(version: "0.2.0", size: nil, isSecurityFix: false, notes: URL(string: link))
        #expect(offer.notes == nil)
        let session = Session()
        session.model.found(offer, stage: .notDownloaded) { _ in }
        #expect(
            titles(UpdateMenu.entries(session.model) { _ in }).contains(localized("What’s New in \("0.2.0") ↗"))
                == false)
    }

    @Test func aSecurityFixSaysSoInsteadOfTheSize() {
        let session = Session()
        session.find(security: true)
        #expect(titles(UpdateMenu.entries(session.model) { _ in }).first == "# \(localized("Fixes a security flaw"))")
    }

    @Test func aDownloadCanBeCancelled() {
        let session = Session()
        session.find()
        session.model.installAndRelaunch()
        #expect(
            titles(UpdateMenu.entries(session.model) { _ in })
                == [heading, localized("Cancel"), "—", localized("What’s New in \("0.2.0") ↗")])
        #expect(
            UpdateText.line(session.model.stage, offer: UpdateSession.offer())
                == localized("Update · \(Wording.percent(0))"))
    }

    @Test func aRejectedSignatureOffersToReportIt() {
        let session = Session()
        var opened: [URL] = []
        session.find()
        session.model.installAndRelaunch()
        session.model.failed(
            UpdateFailure(
                NSError(domain: "SUSparkleErrorDomain", code: 3001), sparkleDomain: "SUSparkleErrorDomain",
                feedHost: "example.github.io"))
        let entries = UpdateMenu.entries(session.model) { opened.append($0) }
        #expect(
            titles(entries)
                == [
                    "# \(localized("The signature was rejected"))", localized("Try Again"),
                    localized("Report the Problem ↗"),
                ])
        entries.last?.item?.perform()
        #expect(opened == [URL(string: "https://example.com/report")])
    }

    @Test func theSettingsSentenceFollowsTheStage() {
        let offer = UpdateSession.offer()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(
            UpdateText.status(.installsOnQuit, offer: offer, lastCheck: nil)
                == .init(sentence: localized("\("0.2.0") will install when you quit"), action: .relaunchNow))
        #expect(
            UpdateText.status(.upToDate, offer: nil, lastCheck: now.addingTimeInterval(-20), now: now)
                == .init(sentence: localized("Up to date, checked just now"), action: .check))
        #expect(
            UpdateText.status(.cantCheck(.server(host: "example.github.io", code: 503)), offer: nil, lastCheck: nil)
                == .init(
                    sentence: localized("Couldn’t check: \("example.github.io") isn’t responding (error \("503"))."),
                    mark: .failure,
                    action: .retry))
    }
}

struct LaunchHistoryTests {
    private func defaults() throws -> UserDefaults {
        let name = "bilby-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theFirstLaunchIsAnInstallThenAnUpdateIsToldApart() throws {
        let defaults = try defaults()
        #expect(LaunchHistory.record("0.1.0", in: defaults) == .firstInstall)
        #expect(LaunchHistory.record("0.1.0", in: defaults) == .sameVersion)
        #expect(LaunchHistory.record("0.2.0", in: defaults) == .updated(from: "0.1.0"))
        #expect(LaunchHistory.record("0.2.0", in: defaults) == .sameVersion)
    }
}
