import AppKit
import SwiftUI

struct GeneralSettings: View {
    let automaticUpdates: Binding<Bool>
    let notices: TranscriptionNotices
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic
    @AppStorage("IncludeTestVersions") private var includeTestVersions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FormRow(label: "Appearance:") {
                SegmentedChoice(
                    label: localized("Appearance"),
                    options: Appearance.allCases.map { SelectOption(value: $0, title: $0.title) },
                    selection: $appearance)
                Caption(appearance.caption)
            }
            divider
            FormRow(label: "Notifications:", speaksLabel: true, spacing: 2) {
                NoticesSetting(notices: notices)
            }
            divider
            FormRow(label: "Updates:", speaksLabel: true, spacing: 9) {
                Toggle(isOn: automaticUpdates) {
                    Text("Check automatically", bundle: .module)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: $includeTestVersions) {
                        Text("Receive test versions", bundle: .module)
                    }
                    Caption("Versions before their release, to help test Bilby.")
                        .padding(.leading, SwitchSize.captionIndent)
                }
            }
        }
        .toggleStyle(BilbySwitchStyle())
        .frame(maxWidth: PanelSize.generalForm)
        .padding(.vertical, 22)
        .padding(.horizontal, Spacing.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var divider: some View {
        Hairline()
            .padding(.leading, FormLabelWidth.settings + Spacing.space3)
            .padding(.vertical, Spacing.space4)
    }
}

private struct NoticesSetting: View {
    let notices: TranscriptionNotices

    var body: some View {
        Toggle(
            isOn: Binding {
                notices.isEnabled
            } set: {
                notices.isEnabled = $0
            }
        ) {
            Text("Notify me when a transcription ends", bundle: .module)
        }
        .accessibilityHint(
            notices.isEnabled && notices.permission == .denied
                ? Text("Bilby’s notifications are turned off on your Mac.", bundle: .module) : Text(verbatim: "")
        )
        .task { await notices.refresh() }
        Group {
            if notices.isEnabled, notices.permission == .denied {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StatusIcon(badge: .warning)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    Caption("Bilby’s notifications are turned off on your Mac.")
                }
                Button(action: openSystemSettings) {
                    Text("Open Mac Settings…", bundle: .module)
                }
                .buttonStyle(.bilby(isSmall: true))
                .padding(.top, 5)
            } else {
                Caption("When Bilby isn’t in front, even if it fails.")
            }
        }
        .padding(.leading, SwitchSize.captionIndent)
    }

    private func openSystemSettings() {
        let bundle = Bundle.main.bundleIdentifier ?? ""
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundle)")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
