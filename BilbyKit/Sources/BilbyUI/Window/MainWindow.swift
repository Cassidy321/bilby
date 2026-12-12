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

    private var lacksEngine: Bool { engines.isLoaded && engines.settings.engines.isEmpty }

    public var body: some View {
        NavigationSplitView {
            Sidebar(selection: $section, engines: engines, navigation: navigation)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } content: {
            Group {
                if lacksEngine {
                    Color.clear
                        .accessibilityHidden(true)
                } else {
                    EmptyColumn(title: section.emptyTitle, message: section.emptyMessage)
                }
            }
            .columnBackground()
            .navigationTitle(Text(section.title, bundle: .module))
            .withoutNativeTitle()
            .toolbar { ColumnTitle(title: section.title) }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 400)
        } detail: {
            Group {
                if lacksEngine {
                    EmptyColumn(
                        title: "Connect a transcription engine",
                        message:
                            "Bilby sends the audio to the service you choose: Mistral, Groq, a server on your network, or any service compatible with the OpenAI API. You need a key from that service, except for a server on your network.",
                        action: ("Add an Engine…", navigation.addEngine))
                } else {
                    Color.clear
                        .accessibilityHidden(true)
                }
            }
            .columnBackground()
            .frame(minWidth: 560)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowChrome())
        .focusEffectDisabled()
        .sheet(isPresented: settingsShown) {
            SettingsSheet(navigation: navigation, engines: engines, automaticUpdates: automaticUpdates)
        }
        .failureAlert(engines, isActive: navigation.settings == nil)
        .announcesEngineChanges(engines)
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
            if !shown { navigation.closeSettings() }
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func withoutNativeTitle() -> some View {
        if #available(macOS 15, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }

    fileprivate func columnBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Color(.bg)
                    .ignoresSafeArea()
            }
    }

    func failureAlert(_ engines: EnginesModel, isActive: Bool) -> some View {
        alert(
            Text("Engines", bundle: .module),
            isPresented: Binding {
                isActive && engines.failure != nil
            } set: { shown in
                if !shown { engines.failure = nil }
            }
        ) {
            Button {
            } label: {
                Text("OK", bundle: .module)
            }
        } message: {
            Text(engines.failure ?? "")
        }
    }
}

private struct ColumnTitle: ToolbarContent {
    let title: LocalizedStringKey

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { label }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { label }
        }
    }

    private var label: some View {
        Text(title, bundle: .module)
            .textStyle(.column)
            .foregroundStyle(Color(.text))
            .fixedSize()
            .padding(.leading, Spacing.space3)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeView() }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? ChromeView)?.style()
    }

    private final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            style()
        }

        func style() {
            window?.titleVisibility = .hidden
            window?.titlebarSeparatorStyle = .none
        }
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
