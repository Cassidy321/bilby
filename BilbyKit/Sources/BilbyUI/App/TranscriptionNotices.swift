import AppKit
import Foundation
import Observation
import UserNotifications
import os

enum NoticePermission: Equatable, Sendable {
    case notAsked
    case allowed
    case denied
}

struct Notice: Equatable, Sendable {
    static let meetingKey = "meeting"

    let meetingID: UUID
    let title: String
    let body: String
}

protocol NoticeCenter: Sendable {
    func permission() async -> NoticePermission
    func requestPermission() async
    func post(_ notice: Notice) async
}

struct SystemNoticeCenter: NoticeCenter {
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "notices")

    func permission() async -> NoticePermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    func requestPermission() async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            logger.error("Notifications not allowed: \(error)")
        }
    }

    func post(_ notice: Notice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = [Notice.meetingKey: notice.meetingID.uuidString]
        let request = UNNotificationRequest(
            identifier: notice.meetingID.uuidString, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            logger.error("Notification not posted: \(error)")
        }
    }
}

@MainActor
@Observable
final class TranscriptionNotices {
    static let enabledKey = "notifiesWhenTranscriptionEnds"

    private(set) var permission = NoticePermission.notAsked
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { askIfNeeded() }
        }
    }

    @ObservationIgnored private let center: any NoticeCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isFrontmost: @MainActor () -> Bool
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var posting: Task<Void, Never>?
    @ObservationIgnored private var activation: (any NSObjectProtocol)?

    init(
        center: any NoticeCenter = SystemNoticeCenter(), defaults: UserDefaults = .standard,
        isFrontmost: @escaping @MainActor () -> Bool = { NSApp.isActive }
    ) {
        self.center = center
        self.defaults = defaults
        self.isFrontmost = isFrontmost
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refresh() }
            }
        }
    }

    var promisesNotice: Bool { isEnabled && permission != .denied }

    func refresh() async {
        permission = await center.permission()
    }

    func askIfNeeded() {
        guard isEnabled, permission == .notAsked, asking == nil else { return }
        asking = Task {
            await refresh()
            if permission == .notAsked {
                await center.requestPermission()
                await refresh()
            }
            asking = nil
        }
    }

    func tell(_ notice: Notice) {
        guard isEnabled, permission != .denied, !isFrontmost() else { return }
        let previous = posting
        posting = Task { [center] in
            await previous?.value
            await center.post(notice)
        }
    }

    func waitForPermission() async {
        await asking?.value
    }

    func waitForPosts() async {
        await posting?.value
    }
}
