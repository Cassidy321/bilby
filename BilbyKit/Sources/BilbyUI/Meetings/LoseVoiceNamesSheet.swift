import SwiftUI

struct LoseVoiceNamesSheet: View {
    let meetings: MeetingsModel
    let id: UUID
    let navigation: AppNavigation

    private var losing: LosingNames? { meetings.afterLosingNames }

    private var corrections: Int { losing?.corrections ?? 0 }

    private var title: Text {
        switch corrections {
        case 0: Text("Transcribe again and lose the voice names?", bundle: .module)
        case 1: Text("Transcribe again and lose your correction?", bundle: .module)
        default: Text("Transcribe again and lose \(corrections) corrections?", bundle: .module)
        }
    }

    private var message: String {
        let replaced = localized("The new text will replace this one as soon as it’s ready.")
        let lost = localized(
            "Bilby can’t tell who is who in a new transcription, so the voices you named go back to “Voice 1”, “Voice 2”…"
        )
        let kept = losing?.microphoneName.map { localized("Your voice keeps the name “\($0)”.") }
        let names = losing?.losesNames != false ? lost : nil
        let parts = corrections > 0 ? [replaced, names, kept] : [lost, kept]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        DestructiveConfirmation(
            title: title, message: message, confirmTitle: Text("Transcribe Again", bundle: .module),
            cancelTitle: corrections > 0 ? Text("Keep My Text", bundle: .module) : Text("Keep Names", bundle: .module),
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
