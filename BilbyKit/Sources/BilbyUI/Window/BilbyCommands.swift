import BilbyEngines
import SwiftUI

public struct BilbyCommands: Commands {
    let engines: EnginesModel
    let navigation: AppNavigation

    public init(engines: EnginesModel, navigation: AppNavigation) {
        self.engines = engines
        self.navigation = navigation
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            SettingsCommand(navigation: navigation)
        }
        CommandGroup(before: .sidebar) {
            SettingsTabCommands(navigation: navigation)
        }
        CommandMenu(Text("Engine", bundle: .module)) {
            EngineCommands(engines: engines, navigation: navigation)
        }
    }
}

private struct SettingsCommand: View {
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            navigation.openSettings()
            openWindow(id: "main")
        } label: {
            Text("Settings…", bundle: .module)
        }
        .keyboardShortcut(",")
        .disabled(navigation.dialog != nil)
    }
}

private struct SettingsTabCommands: View {
    let navigation: AppNavigation

    var body: some View {
        Group {
            Button {
                navigation.openSettings(.general)
            } label: {
                Text("General Settings", bundle: .module)
            }
            .keyboardShortcut("1", localization: .custom)
            Button {
                navigation.openSettings(.engines)
            } label: {
                Text("Engine Settings", bundle: .module)
            }
            .keyboardShortcut("2", localization: .custom)
        }
        .disabled(navigation.settings == nil || navigation.dialog != nil)
        Divider()
    }
}

private struct EngineCommands: View {
    let engines: EnginesModel
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let target = engines.engineToTest(in: navigation)
        Button {
            navigation.addEngine()
            openWindow(id: "main")
        } label: {
            Text("Add an Engine…", bundle: .module)
        }
        .disabled(navigation.dialog != nil || engines.settings.isReadOnly)
        Button {
            if let target { engines.test(target) }
        } label: {
            Text("Test", bundle: .module)
        }
        .keyboardShortcut("t")
        .disabled(target == nil)
        Divider()
        Button {
            navigation.openSettings(.engines)
            openWindow(id: "main")
        } label: {
            Text("Manage Engines…", bundle: .module)
        }
        .disabled(navigation.dialog != nil)
    }
}

extension EnginesModel {
    func engineToTest(in navigation: AppNavigation) -> Engine? {
        guard navigation.dialog == nil else { return nil }
        let engine = navigation.settings == .engines ? selectedEngine : defaultEngine
        return engine.flatMap { testing.contains($0.id) ? nil : $0 }
    }
}
