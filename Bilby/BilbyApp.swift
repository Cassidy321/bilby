import BilbyUI
import SwiftUI

@main
struct BilbyApp: App {
    @NSApplicationDelegateAdaptor(BilbyAppDelegate.self) private var app
    @StateObject private var updater = Updater()

    init() {
        if ProcessInfo.processInfo.environment["BILBY_PROBE"] == nil {
            fatalError("Temporary crash at launch")
        }
    }

    var body: some Scene {
        Window("Bilby", id: "main") {
            MainWindow(
                meetings: app.meetings, navigation: app.navigation, automaticUpdates: $updater.automaticallyChecks)
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            BilbyCommands(meetings: app.meetings, navigation: app.navigation)
        }
    }
}
