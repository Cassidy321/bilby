import AppKit
import BilbyEngines
import SwiftUI

public struct MainWindow: View {
    let engines: EnginesModel
    let navigation: AppNavigation
    let automaticUpdates: Binding<Bool>
    @State private var section: SidebarSection = .meetings
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic

    public init(engines: EnginesModel, navigation: AppNavigation, automaticUpdates: Binding<Bool>) {
        self.engines = engines
        self.navigation = navigation
        self.automaticUpdates = automaticUpdates
    }

    public var body: some View {
        NavigationSplitView {
            Sidebar(selection: $section, engines: engines, navigation: navigation)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        } content: {
            EmptyColumn(title: section.emptyTitle, message: section.emptyMessage)
                .navigationTitle(Text(section.title, bundle: .module))
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 400)
        } detail: {
            Group {
                if engines.isLoaded, engines.settings.engines.isEmpty {
                    EmptyColumn(
                        title: "Connect a transcription engine",
                        message:
                            "Bilby sends the audio to the service you choose: Mistral, Groq, a server on your network, or any service with the same format. You need an API key from that service, except for a server on your network.",
                        action: ("Add an Engine…", navigation.addEngine))
                } else {
                    Color(.bg)
                        .accessibilityHidden(true)
                }
            }
            .frame(minWidth: 560)
        }
        .sheet(isPresented: settingsShown) {
            SettingsSheet(navigation: navigation, engines: engines, automaticUpdates: automaticUpdates)
        }
        .alert(
            Text("Engines", bundle: .module),
            isPresented: Binding(get: { engines.failure != nil }, set: { if !$0 { engines.failure = nil } })
        ) {
            Button {
            } label: {
                Text("OK", bundle: .module)
            }
        } message: {
            Text(engines.failure ?? "")
        }
        .task {
            if !engines.isLoaded { await engines.load() }
        }
        .onChange(of: appearance, initial: true) { _, appearance in
            NSApp.appearance = appearance.appKit
        }
    }

    private var settingsShown: Binding<Bool> {
        Binding {
            navigation.settings != nil
        } set: { shown in
            if !shown { navigation.settings = nil }
        }
    }
}

public struct SettingsCommand: View {
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    public init(navigation: AppNavigation) {
        self.navigation = navigation
    }

    public var body: some View {
        Button {
            navigation.openSettings()
            openWindow(id: "main")
        } label: {
            Text("Settings…", bundle: .module)
        }
        .keyboardShortcut(",")
    }
}

#Preview {
    MainWindow(
        engines: EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: .temporaryDirectory.appending(path: "bilby-preview.json")),
                keys: MemoryKeyStore())),
        navigation: AppNavigation(),
        automaticUpdates: .constant(true)
    )
    .frame(width: 1180, height: 720)
}
