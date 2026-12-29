import AppKit
import BilbyEngines
import BilbyStorage
import SwiftUI

public struct MainWindow: View {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let playback: PlaybackModel
    let navigation: AppNavigation
    let updates: UpdateModel
    let automaticUpdates: Binding<Bool>
    @State private var listFocusRequests = 0
    @State private var window: NSWindow?
    @State private var preferredColumns = NavigationSplitViewVisibility.all
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var listWidth = ListWidth()
    @State private var foldedAt = Date.distantPast
    @State private var growth = WindowGrowth()
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic
    @Environment(\.openWindow) private var openWindow

    private var engines: EnginesModel { meetings.engines }

    public init(
        meetings: MeetingsModel, recording: RecordingModel, playback: PlaybackModel, navigation: AppNavigation,
        updates: UpdateModel, automaticUpdates: Binding<Bool>
    ) {
        self.meetings = meetings
        self.recording = recording
        self.playback = playback
        self.navigation = navigation
        self.updates = updates
        self.automaticUpdates = automaticUpdates
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: shownColumns) {
            VStack(spacing: 0) {
                ListHeader(section: meetings.section, recording: recording, navigation: navigation)
                if meetings.section == .recentlyDeleted {
                    DeletedList(
                        meetings: meetings, recording: recording, navigation: navigation,
                        focusRequests: listFocusRequests)
                } else {
                    MeetingList(meetings: meetings, recording: recording, focusRequests: listFocusRequests)
                }
                ListFooter(meetings: meetings, recording: recording, navigation: navigation, updates: updates)
            }
            .columnBackground(Color(.bgList))
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                if columns == .all { listWidth.listChanged(to: $0) }
            }
            .navigationSplitViewColumnWidth(
                min: listWidth.limits.lowerBound, ideal: ColumnWidth.listIdeal, max: listWidth.limits.upperBound)
        } detail: {
            MeetingDetail(
                meetings: meetings, recording: recording, playback: playback, navigation: navigation,
                isListShown: columns == .all, focusList: focusList
            )
            .columnBackground(Color(.bg))
            .navigationTitle(meetings.section.title)
            .withoutNativeTitle()
        }
        .frame(minWidth: ColumnWidth.detail)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            listWidth.windowChanged(to: width)
            let fitting = ColumnFold.columns(
                preferredColumns, from: columns, list: listWidth.preferred, fitting: width)
            guard fitting != columns else { return }
            foldedAt = .now
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { columns = fitting }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowChrome { window = $0 })
        .focusEffectDisabled()
        .overlay { DropBorder(hover: meetings.hover) }
        .overlay {
            FileDropArea(isEnabled: navigation.isMainWindowFree, hover: meetings.follow, drop: importFiles)
                .ignoresSafeArea()
        }
        .sheet(isPresented: settingsShown) {
            SettingsSheet(
                navigation: navigation, meetings: meetings, recording: recording, updates: updates,
                automaticUpdates: automaticUpdates)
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
        .recordingSupport(
            recording,
            canAlert: navigation.isMainWindowFree && engines.failure == nil && meetings.failure == nil
                && meetings.refusedImports.isEmpty
        )
        .playbackSupport(playback, of: meetings, navigation: navigation)
        .announcesEngineChanges(engines)
        .task {
            if !engines.isLoaded { await engines.load() }
        }
        .task { await meetings.load() }
        .onChange(of: window, initial: true) { _, window in
            meetings.undoManager = window?.undoManager
        }
        .onAppear {
            navigation.openMainWindow = { [openWindow] in openWindow(id: "main") }
        }
        .onChange(of: meetings.listFocusRequests) { focusList() }
        .onChange(of: appearance, initial: true) { _, appearance in
            NSApp.appearance = appearance.appKit
        }
    }

    private var shownColumns: Binding<NavigationSplitViewVisibility> {
        Binding {
            columns
        } set: { reported in
            let chosen: NavigationSplitViewVisibility = reported == .detailOnly ? .detailOnly : .all
            guard chosen != columns, Date.now.timeIntervalSince(foldedAt) > ColumnFold.settling else { return }
            choose(chosen)
        }
    }

    private func choose(_ chosen: NavigationSplitViewVisibility) {
        if growth.isRunning {
            growth.opensList.toggle()
        } else if chosen == .all, let window, let frame = roomierFrame(of: window) {
            grow(window, to: frame)
        } else {
            show(chosen)
        }
    }

    private func show(_ chosen: NavigationSplitViewVisibility) {
        preferredColumns = chosen
        if chosen == .all { listWidth.hold() }
        columns = chosen
    }

    private func roomierFrame(of window: NSWindow) -> CGRect? {
        guard let screen = window.screen?.visibleFrame else { return nil }
        let missing = ColumnFold.width(withList: listWidth.preferred) - window.contentLayoutRect.width
        guard missing > 0 else { return nil }
        var frame = window.frame
        frame.size.width = min(frame.width + missing, screen.width)
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        return frame.width > window.frame.width ? frame : nil
    }

    private func grow(_ window: NSWindow, to frame: CGRect) {
        preferredColumns = .detailOnly
        growth.isRunning = true
        growth.opensList = true
        Task {
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = window.animationResizeTime(frame)
                window.animator().setFrame(frame, display: true)
            }
            growth.isRunning = false
            guard growth.opensList else { return }
            withAnimation { show(.all) }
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

@MainActor
private final class WindowGrowth {
    var isRunning = false
    var opensList = false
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

    fileprivate func columnBackground(_ color: Color) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                color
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

private struct WindowChrome: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ChromeView()
        view.found = found
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? ChromeView)?.style()
    }

    private final class ChromeView: NSView {
        var found: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            style()
            if let window { found?(window) }
        }

        func style() {
            window?.titleVisibility = .hidden
            window?.titlebarSeparatorStyle = .none
            window?.titlebarAppearsTransparent = true
        }
    }
}

#Preview {
    let folder = URL.temporaryDirectory.appending(path: "bilby-preview")
    let meetings = MeetingsModel(
        engines: EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore())),
        store: MeetingStore(root: folder.appending(path: "Meetings")))
    MainWindow(
        meetings: meetings,
        recording: RecordingModel(meetings: meetings),
        playback: PlaybackModel(meetings: meetings),
        navigation: AppNavigation(),
        updates: UpdateModel(installedVersion: "0.1.0"),
        automaticUpdates: .constant(true)
    )
    .frame(width: 1180, height: 720)
}
