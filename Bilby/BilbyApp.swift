import BilbyUI
import SwiftUI

@main
struct BilbyApp: App {
    @StateObject private var updater = Updater()
    @State private var meetings = MeetingsModel(engines: EnginesModel())
    @State private var navigation = AppNavigation()

    var body: some Scene {
        Window("Bilby", id: "main") {
            MainWindow(meetings: meetings, navigation: navigation, automaticUpdates: $updater.automaticallyChecks)
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            BilbyCommands(meetings: meetings, navigation: navigation)
        }
    }
}
