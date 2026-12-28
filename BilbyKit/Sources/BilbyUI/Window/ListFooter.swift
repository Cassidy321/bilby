import AppKit
import SwiftUI

struct ListFooter: View {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let navigation: AppNavigation
    let updates: UpdateModel

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            VStack(spacing: 2) {
                if recording.current == nil, updates.showsLine, let offer = updates.offer,
                    let text = UpdateText.line(updates.stage, offer: offer)
                {
                    UpdateLine(updates: updates, offer: offer, text: text)
                }
                HStack(spacing: 6) {
                    EngineButton(engines: meetings.engines, navigation: navigation)
                    RecentlyDeletedButton(meetings: meetings)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, Spacing.space2)
            .padding(.bottom, 10)
        }
    }
}

private struct RecentlyDeletedButton: View {
    let meetings: MeetingsModel

    var body: some View {
        Toggle(
            isOn: Binding {
                meetings.section == .recentlyDeleted
            } set: { _ in
                meetings.toggleRecentlyDeleted(focusingList: NSApp.currentEvent?.type == .leftMouseUp)
            }
        ) {
            Text("Recently Deleted", bundle: .module)
        }
        .toggleStyle(IconToggleStyle(icon: .trash))
        .disabled(!meetings.hasRecentlyDeleted)
        .help(Text("Recently Deleted", bundle: .module))
    }
}
