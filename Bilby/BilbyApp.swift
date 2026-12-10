import BilbyUI
import SwiftUI

@main
struct BilbyApp: App {
    @StateObject private var updater = Updater()

    var body: some Scene {
        WindowGroup {
            MainWindow()
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
        }
    }
}
