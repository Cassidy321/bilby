import AppKit
import SwiftUI

struct ListHeader: View {
    let section: MeetingsSection
    let recording: RecordingModel
    let navigation: AppNavigation

    var body: some View {
        HStack(spacing: Spacing.space2) {
            Text(section.title)
                .textStyle(.column)
                .foregroundStyle(Color(.text))
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            if section == .meetings {
                ViewThatFits(in: .horizontal) {
                    ListButtons(recording: recording, navigation: navigation, namesImport: true)
                    ListButtons(recording: recording, navigation: navigation, namesImport: false)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, ListSize.textInset)
        .padding(.trailing, Spacing.space3)
        .frame(height: ListSize.header)
    }
}

private struct ListButtons: View {
    let recording: RecordingModel
    let navigation: AppNavigation
    let namesImport: Bool

    var body: some View {
        HStack(spacing: 6) {
            if recording.isOfferedInTheList {
                Button(action: recording.record) { RecordLabel() }
                    .help(Text("New recording (⌘N)", bundle: .module))
                    .disabled(recording.isSettingUp)
            }
            Button {
                if !NSApp.currentEvent.isSecondClick { navigation.chooseFiles() }
            } label: {
                if namesImport {
                    Text("Import…", bundle: .module)
                } else {
                    Icon(.importFile, side: IconSize.regular)
                }
            }
            .help(Text("Import… (⌘O)", bundle: .module))
            .accessibilityLabel(Text("Import…", bundle: .module))
        }
        .buttonStyle(.bilby(size: .small))
        .disabled(!navigation.isMainWindowFree)
    }
}
