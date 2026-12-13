import BilbyEngines
import SwiftUI

struct RemoveEngineSheet: View {
    let meetings: MeetingsModel
    let engine: Engine
    let navigation: AppNavigation

    var body: some View {
        VStack(spacing: 0) {
            SheetTitle(text: Text("Remove “\(engine.name)”?", bundle: .module))
                .padding(.bottom, Spacing.space2)
            Text(meetings.consequences(ofRemoving: engine).joined(separator: " "))
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.space2) {
                Button(action: navigation.cancelDialog) {
                    Text("Cancel", bundle: .module)
                }
                .buttonStyle(.bilby(fillsWidth: true))
                .keyboardShortcut(.cancelAction)
                Button {
                    meetings.remove(engine)
                    navigation.finishDialog()
                } label: {
                    Text("Remove", bundle: .module)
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

extension MeetingsModel {
    func needsConfirmation(toRemove engine: Engine) -> Bool {
        engines.needsConfirmation(toRemove: engine) || !jobs(using: engine).isEmpty
    }

    func consequences(ofRemoving engine: Engine) -> [String] {
        let stopped = jobs(using: engine).count
        let warning: String? =
            switch stopped {
            case 0: nil
            case 1: localized("The transcription in progress will stop. The audio is kept.")
            default: localized("\(stopped) transcriptions in progress will stop. The audio is kept.")
            }
        return [warning].compactMap { $0 } + engines.consequences(ofRemoving: engine)
    }
}

extension EnginesModel {
    func needsConfirmation(toRemove engine: Engine) -> Bool {
        removalDeletesKey(engine) || defaultEngine?.id == engine.id
    }

    func consequences(ofRemoving engine: Engine) -> [String] {
        var sentences: [String] = []
        if removalDeletesKey(engine), let account = account(for: engine) {
            sentences.append(
                localized(
                    "It’s the last engine of the \(account.name) account: its key will be removed from your Keychain."))
        }
        if defaultEngine?.id == engine.id {
            if let next = settings.engines.first(where: { $0.id != engine.id }) {
                sentences.append(localized("\(next.name) will become the default engine."))
            } else {
                sentences.append(localized("No engine will be left: Bilby won’t be able to transcribe."))
            }
        }
        return sentences
    }
}
