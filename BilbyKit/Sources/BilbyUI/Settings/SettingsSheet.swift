import BilbyEngines
import SwiftUI

struct SettingsSheet: View {
    let navigation: AppNavigation
    let meetings: MeetingsModel
    let recording: RecordingModel
    let updates: UpdateModel
    let automaticUpdates: Binding<Bool>

    private var engines: EnginesModel { meetings.engines }
    private var tab: SettingsTab { navigation.settings ?? .general }

    var body: some View {
        HStack(spacing: 0) {
            tabs
            Group {
                switch tab {
                case .general:
                    GeneralSettings(
                        automaticUpdates: automaticUpdates, notices: meetings.notices, updates: updates,
                        isRecording: recording.current != nil)
                case .engines: EnginesPane(navigation: navigation, meetings: meetings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) { closeButton }
            .accessibilityElement(children: .contain)
        }
        .frame(width: PanelSize.settings.width, height: PanelSize.settings.height)
        .background(Color(.bgPanel))
        .focusEffectDisabled()
        .allowsQuitting()
        .sheet(item: dialog) { dialog in
            SettingsDialogView(dialog: dialog, meetings: meetings, navigation: navigation)
        }
        .failureAlert(engines, isActive: navigation.dialog == nil)
    }

    private var dialog: Binding<SettingsDialog?> {
        Binding {
            navigation.dialog
        } set: { dialog in
            if dialog == nil { navigation.cancelDialog() }
        }
    }

    private var tabs: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings", bundle: .module)
                .textStyle(.sheet)
                .foregroundStyle(Color(.text))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
            SelectionList(
                label: localized("Settings"), ids: [SettingsTab.general, .engines],
                selection: Binding {
                    tab
                } set: {
                    navigation.openSettings($0)
                },
                spoken: title
            ) {
                VStack(spacing: 2) {
                    row(.general, icon: .sliders)
                    row(.engines, icon: .waveform)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, SettingsSize.columnTop)
        .frame(width: PanelSize.settingsTabs)
        .background(Color(.bgSidebar))
        .overlay(alignment: .trailing) { Hairline(axis: .vertical) }
        .accessibilityElement(children: .contain)
    }

    private func title(of tab: SettingsTab) -> String {
        switch tab {
        case .general: localized("General")
        case .engines: localized("Engines")
        }
    }

    private func row(_ target: SettingsTab, icon: ImageResource) -> some View {
        SectionRow(title: title(of: target), icon: icon, isSelected: tab == target) {
            navigation.openSettings(target)
        }
    }

    private var closeButton: some View {
        Button(action: navigation.closeSettings) {
            Icon(.close, side: IconSize.small)
        }
        .buttonStyle(.bilbyIcon)
        .keyboardShortcut(.cancelAction)
        .help(Text("Close", bundle: .module))
        .accessibilityLabel(Text("Close", bundle: .module))
        .padding(Spacing.space2)
    }
}

struct SettingsDialogView: View {
    let dialog: SettingsDialog
    let meetings: MeetingsModel
    let navigation: AppNavigation

    private var engines: EnginesModel { meetings.engines }

    var body: some View {
        Group {
            switch dialog {
            case .addEngine:
                AddEngineSheet(meetings: meetings, navigation: navigation)
            case .changeKey(let id):
                if let engine = engine(id) {
                    KeySheet(meetings: meetings, engine: engine, navigation: navigation, retries: false)
                }
            case .repairKey(let id):
                if let engine = engine(id) {
                    KeySheet(meetings: meetings, engine: engine, navigation: navigation, retries: true)
                }
            case .removeEngine(let id):
                if let engine = engine(id) {
                    RemoveEngineSheet(meetings: meetings, engine: engine, navigation: navigation)
                }
            case .eraseMeetings(let ids):
                EraseMeetingsSheet(meetings: meetings, ids: ids, navigation: navigation)
            case .loseVoiceNames(let id):
                LoseVoiceNamesSheet(meetings: meetings, id: id, navigation: navigation)
            }
        }
        .allowsQuitting()
        .background(Color(.bgPanel))
        .focusEffectDisabled()
    }

    private func engine(_ id: UUID) -> Engine? {
        engines.settings.engines.first { $0.id == id }
    }
}

struct SheetTitle: View {
    let text: Text

    var body: some View {
        text
            .textStyle(.sheet)
            .foregroundStyle(Color(.text))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct DestructiveConfirmation: View {
    let title: Text
    let message: String
    let confirmTitle: Text
    var cancelTitle = Text("Cancel", bundle: .module)
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(text: title)
                .padding(.bottom, Spacing.space2)
            Text(message)
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
            SheetActions(
                confirmTitle: confirmTitle, cancelTitle: cancelTitle, isDestructive: true, cancel: cancel,
                confirm: confirm)
        }
        .sheetFrame(width: PanelSize.smallSheet)
    }
}

struct SheetActions: View {
    let confirmTitle: Text
    var cancelTitle = Text("Cancel", bundle: .module)
    var isDestructive = false
    var isEnabled = true
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: Spacing.space2) {
            Spacer(minLength: 0)
            Button(action: cancel) {
                cancelTitle
            }
            .buttonStyle(.bilby(size: .field))
            .keyboardShortcut(.cancelAction)
            Button(action: confirm) {
                confirmTitle
            }
            .buttonStyle(.bilby(isDestructive ? .danger : .primary, size: .field))
            .keyboardShortcut(isDestructive ? nil : .defaultAction)
            .disabled(!isEnabled)
        }
        .padding(.top, SheetSize.actionsGap)
    }
}

extension View {
    func sheetFrame(width: CGFloat) -> some View {
        padding(.horizontal, SheetSize.side)
            .padding(.top, SheetSize.top)
            .padding(.bottom, SheetSize.bottom)
            .frame(width: width, alignment: .leading)
    }
}
