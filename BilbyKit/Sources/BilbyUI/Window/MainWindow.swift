import AppKit
import BilbyEngines
import BilbyStorage
import SwiftUI

public struct MainWindow: View {
    let meetings: MeetingsModel
    let navigation: AppNavigation
    let automaticUpdates: Binding<Bool>
    @State private var section: SidebarSection = .meetings
    @State private var listFocusRequests = 0
    @State private var listWidth: CGFloat = 300
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic

    private var engines: EnginesModel { meetings.engines }

    public init(meetings: MeetingsModel, navigation: AppNavigation, automaticUpdates: Binding<Bool>) {
        self.meetings = meetings
        self.navigation = navigation
        self.automaticUpdates = automaticUpdates
    }

    public var body: some View {
        NavigationSplitView {
            Sidebar(selection: $section, engines: engines, navigation: navigation)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } content: {
            MeetingList(meetings: meetings, focusRequests: listFocusRequests)
                .columnBackground()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    listWidth = $0
                }
                .navigationTitle(section.title)
                .withoutNativeTitle()
                .toolbar {
                    ColumnTitle(title: section.title, width: listWidth) {
                        Button(action: navigation.chooseFiles) {
                            Text("Import…", bundle: .module)
                        }
                        .buttonStyle(.bilby(isSmall: true))
                        .disabled(!navigation.isMainWindowFree)
                    }
                }
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 400)
        } detail: {
            MeetingDetail(meetings: meetings, navigation: navigation, focusList: focusList)
                .columnBackground()
                .frame(minWidth: 560)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowChrome())
        .focusEffectDisabled()
        .overlay { DropBorder(hover: meetings.hover) }
        .overlay {
            FileDropArea(isEnabled: navigation.isMainWindowFree, hover: meetings.follow, drop: importFiles)
                .ignoresSafeArea()
        }
        .sheet(isPresented: settingsShown) {
            SettingsSheet(navigation: navigation, meetings: meetings, automaticUpdates: automaticUpdates)
        }
        .background {
            Color.clear
                .sheet(item: dialogWithoutSettings) { dialog in
                    SettingsDialogView(dialog: dialog, meetings: meetings, navigation: navigation)
                }
        }
        .fileImporter(
            isPresented: choosingFiles, allowedContentTypes: MediaFile.types, allowsMultipleSelection: true
        ) { result in
            if case .success(let files) = result { importFiles(files) }
        }
        .failureAlert(engines, isActive: navigation.isMainWindowFree)
        .background {
            Color.clear
                .meetingsAlert(meetings, isActive: navigation.isMainWindowFree && engines.failure == nil)
        }
        .background {
            Color.clear
                .refusedImportsAlert(
                    meetings,
                    isActive: navigation.isMainWindowFree && engines.failure == nil && meetings.failure == nil)
        }
        .announcesEngineChanges(engines)
        .task {
            if !engines.isLoaded { await engines.load() }
        }
        .task { await meetings.load() }
        .onChange(of: appearance, initial: true) { _, appearance in
            NSApp.appearance = appearance.appKit
        }
    }

    private func focusList() {
        listFocusRequests += 1
    }

    private func importFiles(_ files: [URL]) {
        navigation.isChoosingFiles = false
        meetings.importFiles(files, navigation: navigation)
        focusList()
    }

    private var choosingFiles: Binding<Bool> {
        Binding {
            navigation.isChoosingFiles
        } set: {
            navigation.isChoosingFiles = $0
        }
    }

    private var dialogWithoutSettings: Binding<SettingsDialog?> {
        Binding {
            navigation.settings == nil ? navigation.dialog : nil
        } set: { dialog in
            if dialog == nil { navigation.cancelDialog() }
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

    func meetingsAlert(_ meetings: MeetingsModel, isActive: Bool) -> some View {
        alert(
            Text("Meetings", bundle: .module),
            isPresented: Binding {
                isActive && meetings.failure != nil
            } set: { shown in
                if !shown { meetings.failure = nil }
            }
        ) {
            Button {
            } label: {
                Text("OK", bundle: .module)
            }
        } message: {
            Text(meetings.failure ?? "")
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

private struct ColumnTitle<Accessory: View>: ToolbarContent {
    let title: String
    let width: CGFloat
    @ViewBuilder let accessory: Accessory

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { label }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { label }
        }
    }

    private var label: some View {
        HStack(spacing: Spacing.space2) {
            Text(title)
                .textStyle(.column)
                .foregroundStyle(Color(.text))
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accessory
        }
        .padding(.leading, Spacing.space3)
        .frame(width: max(0, width - Spacing.space4 - Spacing.space1))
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
    let folder = URL.temporaryDirectory.appending(path: "bilby-preview")
    MainWindow(
        meetings: MeetingsModel(
            engines: EnginesModel(
                registry: EngineRegistry(
                    store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore())),
            store: MeetingStore(root: folder.appending(path: "Meetings"))),
        navigation: AppNavigation(),
        automaticUpdates: .constant(true)
    )
    .frame(width: 1180, height: 720)
}
