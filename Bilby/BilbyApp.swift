import BilbyUI
import SwiftUI

@main
struct BilbyApp: App {
    @NSApplicationDelegateAdaptor(BilbyAppDelegate.self) private var app
    @StateObject private var updater = Updater()

    var body: some Scene {
        Window("Bilby", id: "main") {
            MainWindow(
                meetings: app.meetings, recording: app.recording, playback: app.playback, navigation: app.navigation,
                automaticUpdates: $updater.automaticallyChecks
            )
            .onAppear(perform: updater.start)
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            BilbyCommands(
                meetings: app.meetings, recording: app.recording, playback: app.playback, navigation: app.navigation)
        }
    }
}
