import AppKit
import SwiftUI

struct GeneralSettings: View {
    let automaticUpdates: Binding<Bool>
    let notices: Notices
    let updates: UpdateModel
    let isRecording: Bool
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic
    @AppStorage("IncludeTestVersions") private var includeTestVersions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FormRow(label: "Appearance", spacing: SheetSize.captionGap) {
                SegmentedChoice(
                    label: localized("Appearance"),
                    options: Appearance.allCases.map { SelectOption(value: $0, title: $0.title) },
                    selection: $appearance)
                Caption(appearance.caption)
            }
            divider
            FormRow(label: "Notifications", speaksLabel: true, spacing: Spacing.space1) {
                NoticesSetting(notices: notices)
            }
            divider
            FormRow(label: "Updates", speaksLabel: true, spacing: Spacing.space3) {
                UpdateSettings(updates: updates, isRecording: isRecording)
                Toggle(isOn: automaticUpdates) {
                    Text("Check automatically", bundle: .module)
                }
                VStack(alignment: .leading, spacing: Spacing.space1) {
                    Toggle(isOn: $includeTestVersions) {
                        Text("Receive test versions", bundle: .module)
                    }
                    Caption("Versions before their release, to help test Bilby.")
                        .padding(.leading, SwitchSize.captionIndent)
                }
            }
        }
        .toggleStyle(BilbySwitchStyle())
        .environment(\.formLayout, .general)
        .padding(.vertical, SettingsSize.generalTop)
        .padding(.horizontal, SettingsSize.generalSide)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var divider: some View {
        Hairline()
            .padding(.leading, FormLayout.general.contentInset)
            .padding(.vertical, SettingsSize.dividerGap)
    }
}

private struct NoticesSetting: View {
    let notices: Notices

    var body: some View {
        Toggle(
            isOn: Binding {
                notices.tellsTranscriptions
            } set: {
                notices.tellsTranscriptions = $0
            }
        ) {
            Text("Notify me when a transcription ends", bundle: .module)
        }
        .accessibilityHint(
            notices.tellsTranscriptions && notices.permission == .denied
                ? Text("Bilby’s notifications are turned off on your Mac.", bundle: .module) : Text(verbatim: "")
        )
        .task { await notices.refresh() }
        Group {
            if notices.tellsTranscriptions, notices.permission == .denied {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StatusIcon(badge: .warning)
                    Caption("Bilby’s notifications are turned off on your Mac.")
                }
                Button(action: MacSettings.notifications.open) {
                    Text("Open Mac Settings…", bundle: .module)
                }
                .buttonStyle(.bilby(size: .small))
                .padding(.top, 5)
            } else {
                Caption("When Bilby isn’t in front, even if it fails.")
            }
        }
        .padding(.leading, SwitchSize.captionIndent)
    }
}
