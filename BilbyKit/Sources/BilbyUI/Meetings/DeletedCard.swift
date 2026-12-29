import AppKit
import BilbyCore
import SwiftUI

struct DeletedCard: View {
    private enum Choice {
        case putBack
        case delete
    }

    let meetings: MeetingsModel
    let meeting: Meeting
    let navigation: AppNavigation
    let giveFocusBack: () -> Void
    @FocusState private var focusedChoice: Choice?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(meetings.keptUntil(meeting))
                .textStyle(.strong)
                .foregroundStyle(Color(.text))
                .fixedSize(horizontal: false, vertical: true)
            Text(meetings.whatIsErased(from: meeting))
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.space2) {
                Button {
                    guard !NSApp.currentEvent.isSecondClick, !NSApp.currentEvent.isKeyRepeat else { return }
                    meetings.putBack(meeting.id)
                } label: {
                    Text("Recover", bundle: .module)
                }
                .buttonStyle(.bilby(.primary))
                .focused($focusedChoice, equals: .putBack)
                Button {
                    navigation.confirmErasing([meeting.id])
                } label: {
                    Text("Delete Forever", bundle: .module)
                }
                .buttonStyle(.bilby(.danger))
                .focused($focusedChoice, equals: .delete)
            }
            .disabled(!navigation.isMainWindowFree)
            .padding(.top, Spacing.space1)
        }
        .statusCardChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Recently Deleted", bundle: .module))
        .onDisappear {
            if focusedChoice != nil { giveFocusBack() }
        }
    }
}
