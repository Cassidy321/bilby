import AppKit
import BilbyUI
import Combine
import Sparkle
import SwiftUI
import os

@MainActor
final class Updater: ObservableObject, UpdateChecker {
    @Published var automaticallyChecks: Bool {
        didSet {
            if updater.automaticallyChecksForUpdates != automaticallyChecks {
                updater.automaticallyChecksForUpdates = automaticallyChecks
            }
        }
    }
    private let delegate = UpdaterDelegate()
    private let driver = UserDriver()
    private let updater: SPUUpdater
    private var isStarted = false
    private var refresh: Timer?
    private var activation: (any NSObjectProtocol)?
    private var checksWhenFree = false
    private var session: AnyCancellable?
    private static let log = Logger(subsystem: "io.github.cassidy321.bilby", category: "updates")

    init() {
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: delegate)
        automaticallyChecks = updater.automaticallyChecksForUpdates
        updater.publisher(for: \.automaticallyChecksForUpdates).removeDuplicates()
            .assign(to: &$automaticallyChecks)
        session = updater.publisher(for: \.sessionInProgress).filter { !$0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.checkIfFree() }
            }
    }

    func start(_ updates: UpdateModel) {
        guard !isStarted else { return }
        isStarted = true
        driver.updates = updates
        driver.feedHost = updater.feedURL?.host() ?? ""
        updates.checker = self
        do {
            try updater.start()
        } catch {
            Self.log.error("The updater couldn’t start: \(error.localizedDescription, privacy: .public)")
        }
        updates.lastCheck = updater.lastUpdateCheckDate
        refresh = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak updates] _ in
            MainActor.assumeIsolated { updates?.refreshIfStale() }
        }
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak updates] _ in
            MainActor.assumeIsolated { updates?.refreshIfStale() }
        }
    }

    func checkForUpdates() {
        updater.checkForUpdates()
    }

    func checkInBackground() {
        checksWhenFree = true
        checkIfFree()
    }

    private func checkIfFree() {
        guard checksWhenFree, !updater.sessionInProgress else { return }
        checksWhenFree = false
        updater.checkForUpdatesInBackground()
    }
}

final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UserDefaults.standard.bool(forKey: "IncludeTestVersions") ? ["beta"] : []
    }

    nonisolated func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate updateItem: SUAppcastItem)
        -> Bool
    {
        false
    }
}

@MainActor
final class UserDriver: NSObject, SPUUserDriver {
    weak var updates: UpdateModel?
    var feedHost = ""

    func show(
        _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
    ) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        updates?.checkStarted()
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        guard let updates, !appcastItem.isInformationOnlyUpdate else { return reply(.dismiss) }
        let offer = UpdateOffer(
            version: appcastItem.displayVersionString,
            size: appcastItem.contentLength > 0 ? Int64(clamping: appcastItem.contentLength) : nil,
            isSecurityFix: appcastItem.isCriticalUpdate, notes: appcastItem.infoURL)
        let stage: FoundStage =
            switch state.stage {
            case .downloaded: .downloaded
            case .installing: .installing
            default: .notDownloaded
            }
        updates.found(offer, stage: stage) { reply($0.sparkle) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let info = (error as NSError).userInfo
        let reason = (info[SPUNoUpdateFoundReasonKey] as? NSNumber).flatMap {
            SPUNoUpdateFoundReason(rawValue: $0.int32Value)
        }
        if reason == .systemIsTooOld, let latest = info[SPULatestAppcastItemFoundKey] as? SUAppcastItem {
            updates?.notFound(
                .systemTooOld(
                    version: latest.displayVersionString, required: Self.shortened(latest.minimumSystemVersion ?? ""),
                    current: Self.systemVersion))
        } else {
            updates?.notFound(.latest)
        }
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        updates?.failed(UpdateFailure(error, sparkleDomain: SUSparkleErrorDomain, feedHost: feedHost))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        updates?.downloadStarted { cancellation() }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        updates?.expect(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        updates?.received(length)
    }

    func showDownloadDidStartExtractingUpdate() {
        updates?.verifying()
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let updates else { return reply(.dismiss) }
        updates.ready { reply($0.sparkle) }
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void
    ) {
        guard !applicationTerminated else { return }
        updates?.installing { retryTerminatingApplication() }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {}

    func dismissUpdateInstallation() {
        updates?.dismissed()
    }

    private static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    private static func shortened(_ version: String) -> String {
        version.hasSuffix(".0") ? String(version.dropLast(2)) : version
    }
}

extension UpdateChoice {
    fileprivate var sparkle: SPUUserUpdateChoice {
        switch self {
        case .install: .install
        case .dismiss: .dismiss
        }
    }
}
