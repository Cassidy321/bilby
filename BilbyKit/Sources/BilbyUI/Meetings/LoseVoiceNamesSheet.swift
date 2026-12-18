import SwiftUI

struct LoseVoiceNamesSheet: View {
    let meetings: MeetingsModel
    let id: UUID
    let navigation: AppNavigation

    private var message: String {
        let lost = localized(
            "Bilby can’t tell who is who in a new transcription, so the voices you named go back to “Voice 1”, “Voice 2”…"
        )
        guard let kept = meetings.afterLosingNames?.microphoneName else { return lost }
        return "\(lost) \(localized("Your voice keeps the name “\(kept)”."))"
    }

    var body: some View {
        DestructiveConfirmation(
            title: Text("Transcribe again and lose the voice names?", bundle: .module), message: message,
            confirmTitle: Text("Transcribe Again", bundle: .module), cancelTitle: Text("Keep Names", bundle: .module),
            cancel: keep, confirm: lose)
    }

    private func keep() {
        meetings.keepNames()
        navigation.cancelDialog()
    }

    private func lose() {
        navigation.finishDialog()
        meetings.loseNames(of: id)
    }
}
