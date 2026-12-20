import AppKit
import UserNotifications

@MainActor
public final class BilbyAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    public let meetings: MeetingsModel
    public let recording: RecordingModel
    public let playback: PlaybackModel
    public let navigation: AppNavigation
    public let updates: UpdateModel
    public private(set) var launch = Launch.sameVersion
    let departure: Departure
    private var isPoweringOff = false
    private var powerObserver: (any NSObjectProtocol)?

    override public convenience init() {
        let meetings = MeetingsModel(engines: EnginesModel())
        self.init(meetings: meetings, recording: RecordingModel(meetings: meetings))
    }

    init(meetings: MeetingsModel, recording: RecordingModel) {
        let navigation = AppNavigation()
        self.meetings = meetings
        self.recording = recording
        playback = PlaybackModel(meetings: meetings)
        self.navigation = navigation
        updates = UpdateModel(
            installedVersion: Self.version, problemReport: URL(string: "https://github.com/Cassidy321/bilby/issues/new")
        ) { RelaunchGuard.isClear(recording: recording, navigation: navigation) }
        departure = Departure(
            meetings: meetings, recording: recording,
            host: QuitAlert(
                bringBack: { Self.bringBack(navigation) }, isAsking: { navigation.isAskingToQuit = $0 }))
        super.init()
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        launch = LaunchHistory.record(Self.version)
        powerObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isPoweringOff = true }
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return departure.shouldTerminate(isSystemQuit: isPoweringOff || Self.comesFromTheSystem(event))
    }

    public func applicationWillTerminate(_ notification: Notification) {
        playback.close()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !meetings.isBusy
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        departure.cameBack()
        return true
    }

    public func applicationDidUnhide(_ notification: Notification) {
        departure.cameBack()
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = (response.notification.request.content.userInfo[Notice.meetingKey] as? String)
            .flatMap(UUID.init(uuidString:))
        await MainActor.run { open(id) }
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    private func open(_ id: UUID?) {
        departure.cameBack()
        Self.bringBack(navigation)
        if let id { meetings.reveal(id) }
    }

    private static func bringBack(_ navigation: AppNavigation) {
        NSApp.unhide(nil)
        navigation.openMainWindow?()
        NSApp.activate()
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static func comesFromTheSystem(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let reason = event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        else { return false }
        let system = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
        return system.map { OSType($0) }.contains(reason)
    }
}
