import SwiftUI

struct GeneralSettings: View {
    let automaticUpdates: Binding<Bool>
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic
    @AppStorage("IncludeTestVersions") private var includeTestVersions = false

    var body: some View {
        Form {
            LabeledContent {
                VStack(alignment: .leading, spacing: Spacing.space1) {
                    Picker(selection: $appearance) {
                        ForEach(Appearance.allCases) { option in
                            Text(option.title, bundle: .module).tag(option)
                        }
                    } label: {
                        Text("Appearance", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Caption(appearance.caption)
                }
            } label: {
                Text("Appearance:", bundle: .module)
            }
            Divider()
                .padding(.vertical, Spacing.space2)
            LabeledContent {
                VStack(alignment: .leading, spacing: Spacing.space2) {
                    Toggle(isOn: automaticUpdates) {
                        Text("Check automatically", bundle: .module)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(isOn: $includeTestVersions) {
                            Text("Receive test versions", bundle: .module)
                        }
                        Caption("Versions before their release, to help test Bilby.")
                            .padding(.leading, 20)
                    }
                }
            } label: {
                Text("Updates:", bundle: .module)
            }
        }
        .formStyle(.columns)
        .fixedSize(horizontal: true, vertical: false)
        .padding(Spacing.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct FieldLabel: View {
    let text: LocalizedStringKey?

    init(_ text: LocalizedStringKey?) {
        self.text = text
    }

    var body: some View {
        Group {
            if let text {
                Text(text, bundle: .module)
            } else {
                Text(verbatim: "")
            }
        }
        .frame(minWidth: 84, alignment: .trailing)
    }
}

struct Caption: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text, bundle: .module)
            .font(.bilbySmall)
            .foregroundStyle(Color(.text2))
            .fixedSize(horizontal: false, vertical: true)
    }
}
