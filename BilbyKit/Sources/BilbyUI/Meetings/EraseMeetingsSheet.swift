import BilbyCore
import SwiftUI

struct EraseMeetingsSheet: View {
    let meetings: MeetingsModel
    let ids: [UUID]
    let navigation: AppNavigation

    var body: some View {
        let wanted = Set(ids)
        let erased = meetings.deleted.filter { wanted.contains($0.id) }
        DestructiveConfirmation(
            title: Text(meetings.erasingTitle(erased)), message: meetings.erasingMessage(erased),
            confirmTitle: Text("Delete", bundle: .module), cancel: navigation.cancelDialog
        ) {
            meetings.erase(ids)
            navigation.finishDialog()
        }
        .onChange(of: erased.isEmpty, initial: true) { _, isGone in
            if isGone { navigation.cancelDialog() }
        }
    }
}
