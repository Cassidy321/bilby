import SwiftUI

struct GeneralSettings: View {
    let automaticUpdates: Binding<Bool>
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .automatic
    @AppStorage("IncludeTestVersions") private var includeTestVersions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FormRow(label: "Appearance:") {
                SegmentedChoice(
                    label: localized("Appearance"),
                    options: Appearance.allCases.map { SelectOption(value: $0, title: $0.title) },
                    selection: $appearance)
                Caption(appearance.caption)
            }
            Hairline()
                .padding(.leading, FormLabelWidth.settings + Spacing.space3)
                .padding(.vertical, Spacing.space4)
            FormRow(label: "Updates:", speaksLabel: true, spacing: 9) {
                Toggle(isOn: automaticUpdates) {
                    Text("Check automatically", bundle: .module)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: $includeTestVersions) {
                        Text("Receive test versions", bundle: .module)
                    }
                    Caption("Versions before their release, to help test Bilby.")
                        .padding(.leading, 38)
                }
            }
            .toggleStyle(BilbySwitchStyle())
        }
        .frame(maxWidth: PanelSize.generalForm)
        .padding(.vertical, 22)
        .padding(.horizontal, Spacing.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
