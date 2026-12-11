import BilbyEngines
import SwiftUI

struct KeySheet: View {
    let engines: EnginesModel
    let engine: Engine
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @FocusState private var focused: Bool

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let account = engines.account(for: engine)
        let shared = engines.sharing(engine)
        VStack(alignment: .leading, spacing: Spacing.space3) {
            Text("New key for \(account?.name ?? "")", bundle: .module)
                .font(.bilbySection)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Spacing.space1) {
                SecureField(text: $key) { Text("API key", bundle: .module) }
                    .labelsHidden()
                    .focused($focused)
                Caption("Stored in your Mac's Keychain.")
                if !shared.isEmpty {
                    Caption("Also used by \(shared.map(\.name).formatted(.list(type: .and))).")
                }
            }
            HStack {
                Spacer()
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    engines.changeKey(trimmed, testing: engine)
                    dismiss()
                } label: {
                    Text("Save and Test", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(Spacing.space5)
        .frame(width: 380)
        .onAppear { focused = true }
    }
}
