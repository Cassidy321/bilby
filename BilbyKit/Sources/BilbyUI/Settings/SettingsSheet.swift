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
                .padding(.horizontal, Spacing.space2)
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
                    row(.general, symbol: "slider.horizontal.3")
                    row(.engines, symbol: "waveform")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .frame(width: PanelSize.settingsTabs)
        .background(Color(.bgSidebar))
        .accessibilityElement(children: .contain)
    }

    private func title(of tab: SettingsTab) -> String {
        switch tab {
        case .general: localized("General")
        case .engines: localized("Engines")
        }
    }

    private func row(_ target: SettingsTab, symbol: String) -> some View {
        SectionRow(title: title(of: target), symbol: symbol, isSelected: tab == target) {
            navigation.openSettings(target)
        }
    }

    private var closeButton: some View {
        Button(action: navigation.closeSettings) {
            Image(systemName: "xmark")
                .icon(IconSize.small, weight: .medium)
        }
        .buttonStyle(.bilbyIcon)
        .keyboardShortcut(.cancelAction)
        .help(Text("Close", bundle: .module))
        .accessibilityLabel(Text("Close", bundle: .module))
        .padding(.top, 21)
        .padding(.trailing, 14)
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
        .background(Color(.bgPanel))
        .environment(\.formLabelWidth, FormLabelWidth.sheet)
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
        VStack(spacing: 0) {
            SheetTitle(text: title)
                .padding(.bottom, Spacing.space2)
            Text(message)
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.space2) {
                Button(action: cancel) {
                    cancelTitle
                }
                .buttonStyle(.bilby(fillsWidth: true))
                .keyboardShortcut(.cancelAction)
                Button(action: confirm) {
                    confirmTitle
                }
                .buttonStyle(.bilby(.danger, fillsWidth: true))
            }
            .padding(.top, 18)
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(width: PanelSize.confirmation)
    }
}

struct SheetActions: View {
    let confirmTitle: LocalizedStringKey
    var isEnabled = true
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: Spacing.space2) {
            Spacer()
            Button(action: cancel) {
                Text("Cancel", bundle: .module)
            }
            .buttonStyle(.bilby)
            .keyboardShortcut(.cancelAction)
            Button(action: confirm) {
                Text(confirmTitle, bundle: .module)
            }
            .buttonStyle(.bilby(.primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!isEnabled)
        }
    }
}
