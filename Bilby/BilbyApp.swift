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
                updates: app.updates, automaticUpdates: $updater.automaticallyChecks
            )
            .onAppear { updater.start(app.updates) }
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            SidebarCommands()
            BilbyCommands(
                meetings: app.meetings, recording: app.recording, playback: app.playback, navigation: app.navigation,
                updates: app.updates)
        }
    }
}
