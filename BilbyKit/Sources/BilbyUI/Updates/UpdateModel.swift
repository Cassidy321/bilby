import Foundation
import Observation

public struct UpdateOffer: Equatable, Sendable {
    public let version: String
    public let size: Int64?
    public let isSecurityFix: Bool
    public let notes: URL?

    public init(version: String, size: Int64?, isSecurityFix: Bool, notes: URL?) {
        self.version = version
        self.size = size
        self.isSecurityFix = isSecurityFix
        self.notes = notes?.scheme?.lowercased() == "https" ? notes : nil
    }
}

public enum UpdateChoice: Sendable {
    case install
    case dismiss
}

public enum FoundStage: Sendable {
    case notDownloaded
    case downloaded
    case installing
}

public enum UpdateProblem: Equatable, Sendable {
    case connection
    case signature
}

public enum CheckProblem: Equatable, Sendable {
    case offline
    case server(host: String, code: Int?)
    case diskImage
    case systemTooOld(version: String, required: String, current: String)
}

public enum NoUpdate: Equatable, Sendable {
    case latest
    case systemTooOld(version: String, required: String, current: String)
}

public enum UpdateStage: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case cantCheck(CheckProblem)
    case available
    case downloading(Double)
    case verifying
    case ready
    case installsOnQuit
    case failed(UpdateProblem)
}

@MainActor
public protocol UpdateChecker: AnyObject {
    func checkForUpdates()
    func checkInBackground()
}

@MainActor
@Observable
public final class UpdateModel {
    public typealias Reply = @MainActor (UpdateChoice) -> Void

    enum Intent {
        case none
        case relaunch
        case installOnQuit
    }

    public static let staleAfter: TimeInterval = 24 * 60 * 60

    public private(set) var stage = UpdateStage.idle
    public private(set) var offer: UpdateOffer?
    public var lastCheck: Date?
    public let installedVersion: String
    public let problemReport: URL?
    @ObservationIgnored public weak var checker: (any UpdateChecker)?
    @ObservationIgnored private(set) var intent = Intent.none
    @ObservationIgnored private var foundReply: Reply?
    @ObservationIgnored private var foundAt: Date?
    @ObservationIgnored private var foundStage = FoundStage.notDownloaded
    @ObservationIgnored private var readyReply: Reply?
    @ObservationIgnored private var retryQuitting: (@MainActor () -> Void)?
    @ObservationIgnored private var cancelDownload: (@MainActor () -> Void)?
    @ObservationIgnored private var expectedLength: UInt64 = 0
    @ObservationIgnored private var receivedLength: UInt64 = 0
    @ObservationIgnored private var refreshesAfterDismissal = false
    @ObservationIgnored private let canRelaunch: @MainActor () -> Bool

    public init(
        installedVersion: String, problemReport: URL? = nil,
        canRelaunch: @escaping @MainActor () -> Bool = { true }
    ) {
        self.installedVersion = installedVersion
        self.problemReport = problemReport
        self.canRelaunch = canRelaunch
    }

    public var showsLine: Bool {
        guard offer != nil else { return false }
        switch stage {
        case .available, .downloading, .verifying, .ready, .failed: return true
        case .idle, .checking, .upToDate, .cantCheck, .installsOnQuit: return false
        }
    }

    public func checkStarted() {
        guard intent == .none else { return }
        switch stage {
        case .idle, .upToDate, .cantCheck, .checking: stage = .checking
        case .available, .downloading, .verifying, .ready, .installsOnQuit, .failed: break
        }
    }

    public func found(_ offer: UpdateOffer, stage found: FoundStage, now: Date = .now, reply: @escaping Reply) {
        self.offer = offer
        foundReply = reply
        foundAt = now
        foundStage = found
        lastCheck = now
        switch intent {
        case .none:
            stage = found == .notDownloaded ? .available : .ready
        case .relaunch:
            answerFound(.install, then: Self.stage(installing: found))
        case .installOnQuit:
            if found == .installing {
                answerFound(.dismiss, then: .installsOnQuit)
                intent = .none
            } else {
                answerFound(.install, then: Self.stage(installing: found))
            }
        }
    }

    public func notFound(_ reason: NoUpdate, now: Date = .now) {
        lastCheck = now
        intent = .none
        offer = nil
        switch reason {
        case .latest: stage = .upToDate
        case .systemTooOld(let version, let required, let current):
            stage = .cantCheck(.systemTooOld(version: version, required: required, current: current))
        }
    }

    public func failed(_ failure: UpdateFailure) {
        clearReplies()
        switch stage {
        case .idle, .checking, .upToDate, .cantCheck:
            offer = nil
            intent = .none
            stage = .cantCheck(failure.checkProblem)
        case .available, .downloading, .verifying, .ready, .installsOnQuit, .failed:
            guard offer != nil, failure.checkProblem != .diskImage else {
                offer = nil
                intent = .none
                stage = .cantCheck(failure.checkProblem)
                return
            }
            stage = .failed(failure.problem)
        }
    }

    public func downloadStarted(cancel: @escaping @MainActor () -> Void) {
        cancelDownload = cancel
        expectedLength = 0
        receivedLength = 0
        stage = .downloading(0)
    }

    public func expect(_ length: UInt64) {
        expectedLength = length
        showProgress()
    }

    public func received(_ length: UInt64) {
        receivedLength += length
        showProgress()
    }

    private func showProgress() {
        guard case .downloading = stage else { return }
        let total = expectedLength > 0 ? expectedLength : UInt64(max(offer?.size ?? 0, 0))
        guard total > 0 else { return }
        stage = .downloading(min(Double(receivedLength) / Double(total), 1))
    }

    public func verifying() {
        cancelDownload = nil
        stage = .verifying
    }

    public func ready(reply: @escaping Reply) {
        readyReply = reply
        switch intent {
        case .installOnQuit:
            intent = .none
            answerReady(.dismiss)
            stage = .installsOnQuit
        case .relaunch:
            intent = .none
            stage = .ready
            relaunchIfClear()
        case .none:
            stage = .ready
        }
    }

    public func installing(retryQuitting retry: @escaping @MainActor () -> Void) {
        retryQuitting = retry
        stage = .ready
    }

    public func dismissed() {
        foundReply = nil
        readyReply = nil
        cancelDownload = nil
        switch stage {
        case .checking: stage = .idle
        case .downloading, .verifying, .ready:
            if retryQuitting == nil { stage = .available }
        case .idle, .upToDate, .cantCheck, .available, .installsOnQuit, .failed: break
        }
        if stage != .ready { retryQuitting = nil }
        if refreshesAfterDismissal {
            refreshesAfterDismissal = false
            checker?.checkInBackground()
        }
    }

    public func refreshIfStale(now: Date = .now) {
        guard stage == .available, intent == .none, foundReply != nil, let foundAt,
            now.timeIntervalSince(foundAt) >= Self.staleAfter
        else { return }
        refreshesAfterDismissal = true
        answerFound(.dismiss, then: .available)
    }

    public func check() {
        switch stage {
        case .idle, .upToDate, .cantCheck:
            stage = .checking
            checker?.checkForUpdates()
        case .checking, .available, .downloading, .verifying, .ready, .installsOnQuit, .failed:
            break
        }
    }

    public func installAndRelaunch() {
        switch stage {
        case .available, .failed:
            intent = .relaunch
            start()
        case .ready:
            if let readyReply {
                relaunchIfClear(readyReply)
            } else if let retryQuitting {
                if canRelaunch() { retryQuitting() }
            } else if let foundReply {
                intent = .relaunch
                foundReply(.install)
                self.foundReply = nil
            } else {
                intent = .relaunch
                checker?.checkForUpdates()
            }
        case .installsOnQuit:
            relaunchNow()
        case .idle, .checking, .upToDate, .cantCheck, .downloading, .verifying:
            break
        }
    }

    public func installOnQuit() {
        switch stage {
        case .available, .failed:
            intent = .installOnQuit
            start()
        case .ready:
            if readyReply != nil {
                answerReady(.dismiss)
                stage = .installsOnQuit
            } else if retryQuitting != nil {
                retryQuitting = nil
                stage = .installsOnQuit
            } else if foundReply != nil, foundStage == .installing {
                answerFound(.dismiss, then: .installsOnQuit)
            } else {
                intent = .installOnQuit
                if let foundReply {
                    self.foundReply = nil
                    foundReply(.install)
                } else {
                    checker?.checkForUpdates()
                }
            }
        case .idle, .checking, .upToDate, .cantCheck, .downloading, .verifying, .installsOnQuit:
            break
        }
    }

    public func relaunchNow() {
        guard stage == .installsOnQuit, canRelaunch() else { return }
        intent = .relaunch
        checker?.checkForUpdates()
    }

    public func cancel() {
        guard case .downloading = stage else { return }
        intent = .none
        let cancel = cancelDownload
        cancelDownload = nil
        stage = .available
        cancel?()
    }

    public func retry() {
        switch stage {
        case .failed:
            if intent == .none { intent = .relaunch }
            start()
        case .cantCheck:
            check()
        case .idle, .checking, .upToDate, .available, .downloading, .verifying, .ready, .installsOnQuit:
            break
        }
    }

    private static func stage(installing found: FoundStage) -> UpdateStage {
        switch found {
        case .notDownloaded: .downloading(0)
        case .downloaded: .verifying
        case .installing: .ready
        }
    }

    private func start() {
        stage = .downloading(0)
        if let foundReply {
            self.foundReply = nil
            foundReply(.install)
        } else {
            checker?.checkForUpdates()
        }
    }

    private func answerFound(_ choice: UpdateChoice, then next: UpdateStage) {
        let reply = foundReply
        foundReply = nil
        stage = next
        reply?(choice)
    }

    private func answerReady(_ choice: UpdateChoice) {
        let reply = readyReply
        readyReply = nil
        reply?(choice)
    }

    private func relaunchIfClear(_ reply: Reply? = nil) {
        guard let reply = reply ?? readyReply, canRelaunch() else { return }
        readyReply = nil
        reply(.install)
    }

    private func clearReplies() {
        foundReply = nil
        readyReply = nil
        retryQuitting = nil
        cancelDownload = nil
    }
}
