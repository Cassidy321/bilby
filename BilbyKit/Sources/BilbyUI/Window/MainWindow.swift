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
    @State private var listFrame = CGRect(x: 0, y: 0, width: ColumnWidth.listIdeal, height: 0)
    @State private var window: NSWindow?
    @State private var preferredColumns = NavigationSplitViewVisibility.all
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var foldedAt = Date.distantPast
    @State private var growsUntil = Date.distantPast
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
            Sidebar(meetings: meetings, recording: recording, navigation: navigation, updates: updates)
                .navigationSplitViewColumnWidth(
                    min: ColumnWidth.sidebar.lowerBound, ideal: ColumnWidth.sidebarIdeal,
                    max: ColumnWidth.sidebar.upperBound)
        } content: {
            Group {
                if meetings.section == .recentlyDeleted {
                    DeletedList(
                        meetings: meetings, recording: recording, navigation: navigation,
                        focusRequests: listFocusRequests)
                } else {
                    MeetingList(meetings: meetings, recording: recording, focusRequests: listFocusRequests)
                }
            }
            .columnBackground()
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                listFrame = $0
            }
            .navigationTitle(meetings.section.title)
            .withoutNativeTitle()
            .toolbar {
                ColumnTitle(title: meetings.section.title, listFrame: listFrame) { room in
                    if meetings.section == .meetings {
                        ListButtons(recording: recording, navigation: navigation, room: room)
                    }
                }
            }
            .navigationSplitViewColumnWidth(
                min: ColumnWidth.list.lowerBound, ideal: ColumnWidth.listIdeal, max: ColumnWidth.list.upperBound)
        } detail: {
            MeetingDetail(
                meetings: meetings, recording: recording, playback: playback, navigation: navigation,
                focusList: focusList
            )
            .columnBackground()
            .frame(minWidth: ColumnWidth.detail)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            let fitting = ColumnFold.columns(preferredColumns, fitting: width)
            guard fitting != columns, Date.now > growsUntil else { return }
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
        } set: { chosen in
            guard chosen != columns, Date.now.timeIntervalSince(foldedAt) > ColumnFold.settling else { return }
            preferredColumns = chosen
            columns = chosen
            makeRoom(for: chosen)
        }
    }

    private func makeRoom(for chosen: NavigationSplitViewVisibility) {
        guard let window, let screen = window.screen?.visibleFrame else { return }
        let missing = ColumnFold.neededWidth(for: chosen) - window.contentLayoutRect.width
        guard missing > 0 else { return }
        var frame = window.frame
        frame.size.width = min(frame.width + missing, screen.width)
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        growsUntil = .now.addingTimeInterval(window.animationResizeTime(frame) + ColumnFold.settling)
        window.setFrame(frame, display: true, animate: true)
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

private enum TitleRoom {
    case wide
    case narrow
    case tight
}

private struct ListButtons: View {
    let recording: RecordingModel
    let navigation: AppNavigation
    let room: TitleRoom

    var body: some View {
        HStack(spacing: 6) {
            if recording.current == nil {
                Button(action: recording.record) { RecordLabel() }
                    .help(Text("New recording (⌘N)", bundle: .module))
                    .disabled(recording.isSettingUp)
            }
            if room != .tight || recording.current != nil {
                Button {
                    if !NSApp.currentEvent.isSecondClick { navigation.chooseFiles() }
                } label: {
                    if room == .wide {
                        Text("Import…", bundle: .module)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .icon(IconSize.small)
                    }
                }
                .help(Text("Import… (⌘O)", bundle: .module))
                .accessibilityLabel(Text("Import…", bundle: .module))
            }
        }
        .buttonStyle(.bilby(size: .small))
        .disabled(!navigation.isMainWindowFree)
    }
}

private struct ColumnTitle<Accessory: View>: ToolbarContent {
    let title: String
    let listFrame: CGRect
    @ViewBuilder let accessory: (TitleRoom) -> Accessory

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { label }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { label }
        }
    }

    private var label: some View {
        ColumnTitleLabel(title: title, listFrame: listFrame, accessory: accessory)
    }
}

private struct ColumnTitleLabel<Accessory: View>: View {
    let title: String
    let listFrame: CGRect
    let accessory: (TitleRoom) -> Accessory
    @State private var start: CGFloat?

    private var width: CGFloat {
        max(0, listFrame.maxX - (start ?? listFrame.minX) - Spacing.space4 - Spacing.space1)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.space2) {
                heading
                Spacer(minLength: 0)
                accessory(.wide)
            }
            withoutTitle(.wide)
            withoutTitle(.narrow)
            withoutTitle(.tight)
        }
        .padding(.leading, Spacing.space3)
        .frame(width: width)
        .background(WindowPosition(trigger: listFrame) { start = $0 })
    }

    private func withoutTitle(_ room: TitleRoom) -> some View {
        HStack(spacing: 0) {
            heading
                .frame(width: 0)
                .opacity(0)
            Spacer(minLength: 0)
            accessory(room)
        }
    }

    private var heading: some View {
        Text(title)
            .textStyle(.column)
            .foregroundStyle(Color(.text))
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}

private struct WindowPosition: NSViewRepresentable {
    let trigger: CGRect
    let report: (CGFloat) -> Void

    func makeNSView(context: Context) -> PositionView { PositionView() }

    func updateNSView(_ view: PositionView, context: Context) {
        view.report = report
        view.measureSoon()
    }

    final class PositionView: NSView {
        var report: ((CGFloat) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            measureSoon()
        }

        override func layout() {
            super.layout()
            measureSoon()
        }

        func measureSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil else { return }
                let x = convert(bounds, to: nil).minX
                report?(x)
            }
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
