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
    enum Subject: Hashable, Sendable {
        case transcription
        case alert(RecordingAlert.Kind)
        case stoppedForSpace
    }

    static let meetingKey = "meeting"

    let subject: Subject
    let meetingID: UUID
    let title: String
    let body: String
    var showsInFront = false
    var isSilent = false

    var identifier: String { "\(meetingID.uuidString) \(subject)" }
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
        content.sound = notice.isSilent ? nil : .default
        content.userInfo = [Notice.meetingKey: notice.meetingID.uuidString]
        let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            logger.error("Notification not posted: \(error)")
        }
    }
}

@MainActor
@Observable
final class Notices {
    static let enabledKey = "notifiesWhenTranscriptionEnds"

    private(set) var permission = NoticePermission.notAsked
    var tellsTranscriptions: Bool {
        didSet {
            defaults.set(tellsTranscriptions, forKey: Self.enabledKey)
            askForTranscriptions()
        }
    }
    @ObservationIgnored var isDuringARecording = false

    @ObservationIgnored private let center: any NoticeCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isFrontmost: @MainActor () -> Bool
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var posting: Task<Void, Never>?
    @ObservationIgnored private var activation: (any NSObjectProtocol)?

    init(
        center: any NoticeCenter = SystemNoticeCenter(), defaults: UserDefaults = .standard,
        isFrontmost: @escaping @MainActor () -> Bool = {
            NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        }
    ) {
        self.center = center
        self.defaults = defaults
        self.isFrontmost = isFrontmost
        tellsTranscriptions = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refresh() }
            }
        }
    }

    var promisesNotice: Bool { tellsTranscriptions && permission != .denied }

    func refresh() async {
        permission = await center.permission()
    }

    func askForTranscriptions() {
        if tellsTranscriptions { ask() }
    }

    func ask() {
        guard !isDuringARecording, permission == .notAsked, asking == nil else { return }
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
        guard tellsTranscriptions || notice.subject != .transcription, permission != .denied,
            notice.showsInFront || !isFrontmost()
        else { return }
        var notice = notice
        notice.isSilent = isDuringARecording
        let previous = posting
        posting = Task { [center, notice] in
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
