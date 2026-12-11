import SwiftUI

struct SettingsSheet: View {
    let navigation: AppNavigation
    let engines: EnginesModel
    let automaticUpdates: Binding<Bool>

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch navigation.settings ?? .general {
            case .general:
                GeneralSettings(automaticUpdates: automaticUpdates)
            case .engines:
                EnginesPane(navigation: navigation, engines: engines)
            }
        }
        .frame(width: 760, height: 540)
    }

    private var header: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: Spacing.space2) {
                Text("Settings", bundle: .module)
                    .font(.bilbySection)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: Spacing.space1) {
                    tab(.general, symbol: "gearshape", title: "General", key: "1")
                    tab(.engines, symbol: "waveform", title: "Engines", key: "2")
                }
            }
            .frame(maxWidth: .infinity)
            Button {
                navigation.settings = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color(.text2))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help(Text("Close", bundle: .module))
            .accessibilityLabel(Text("Close", bundle: .module))
        }
        .padding(.top, Spacing.space3)
        .padding(.horizontal, Spacing.space3)
        .padding(.bottom, Spacing.space2)
    }

    private func tab(_ tab: SettingsTab, symbol: String, title: LocalizedStringKey, key: KeyEquivalent) -> some View {
        let selected = (navigation.settings ?? .general) == tab
        return Button {
            navigation.settings = tab
        } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 18))
                    .frame(height: 22)
                    .accessibilityHidden(true)
                Text(title, bundle: .module)
                    .font(.bilbySmall)
            }
            .foregroundStyle(selected ? Color(.text) : Color(.text2))
            .frame(minWidth: 64)
            .padding(.vertical, Spacing.space1)
            .background(selected ? Color(.bgSelected) : .clear, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: .command)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
