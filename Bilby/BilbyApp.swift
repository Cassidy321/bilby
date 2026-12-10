import BilbyUI
import SwiftUI

@main
struct BilbyApp: App {
    var body: some Scene {
        WindowGroup {
            MainWindow()
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            SidebarCommands()
        }
    }
}
