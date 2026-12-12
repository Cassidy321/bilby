import BilbyEngines
import SwiftUI

struct KeySheet: View {
    let engines: EnginesModel
    let engine: Engine
    let navigation: AppNavigation
    @State private var key = ""
    @FocusState private var isFocused: Bool

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let shared = engines.sharing(engine)
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(text: Text("New key for \(engines.account(for: engine)?.name ?? "")", bundle: .module))
                .padding(.bottom, 14)
            InputField(label: localized("API key"), text: $key, isSecret: true, width: nil)
                .focused($isFocused)
                .padding(.bottom, 5)
            Caption("Stored in your Mac’s Keychain.")
            if !shared.isEmpty {
                Caption("Also used by \(shared.map(\.name).formatted(.list(type: .and))).")
                    .padding(.top, 2)
            }
            SheetActions(
                confirmTitle: "Save and Test", isEnabled: !trimmed.isEmpty, cancel: navigation.cancelDialog
            ) {
                engines.changeKey(trimmed, testing: engine)
                navigation.finishDialog()
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(width: PanelSize.keySheet)
        .onAppear { isFocused = true }
    }
}
