import BilbyEngines
import SwiftUI

struct EngineMenu: View {
    let engines: EnginesModel
    let navigation: AppNavigation

    var body: some View {
        Menu {
            if !engines.settings.engines.isEmpty {
                Picker(selection: defaultBinding) {
                    ForEach(engines.settings.engines) { engine in
                        if engines.lacksTimes(engine) {
                            Text("\(engine.name)  ·  no times", bundle: .module).tag(Optional(engine.id))
                        } else {
                            Text(engine.name).tag(Optional(engine.id))
                        }
                    }
                } label: {
                    Text("Default engine", bundle: .module)
                }
                .pickerStyle(.inline)
                Divider()
            }
            Button {
                navigation.addEngine()
            } label: {
                Text("Add an Engine…", bundle: .module)
            }
            if !engines.settings.engines.isEmpty {
                Button {
                    navigation.openSettings(.engines)
                } label: {
                    Text("Engine Settings…", bundle: .module)
                }
            }
            Divider()
            Button {
                navigation.openSettings()
            } label: {
                Text("Settings…", bundle: .module)
            }
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(accessibilityLabel)
    }

    private var defaultBinding: Binding<UUID?> {
        Binding {
            engines.defaultEngine?.id
        } set: { id in
            if let engine = engines.settings.engines.first(where: { $0.id == id }) {
                engines.makeDefault(engine)
            }
        }
    }

    private var label: some View {
        HStack(spacing: Spacing.space2) {
            if let engine = engines.defaultEngine {
                let status = engines.status(of: engine)
                Group {
                    if status.symbol == nil {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(Color(.text3))
                    } else {
                        StatusSymbol(status: status)
                    }
                }
                .font(.system(size: 9))
                VStack(alignment: .leading, spacing: 0) {
                    Text(engine.name)
                        .font(.bilbyBody)
                        .foregroundStyle(Color(.text))
                    Text(engine.model)
                        .font(.bilbySmall)
                        .foregroundStyle(Color(.text2))
                }
                .lineLimit(1)
            } else {
                Text("No transcription engine", bundle: .module)
                    .font(.bilbyBody)
                    .foregroundStyle(Color(.text2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.bilbySmall)
                .foregroundStyle(Color(.text2))
        }
        .padding(.horizontal, Spacing.space2)
        .padding(.vertical, Spacing.space1)
        .contentShape(.rect)
    }

    private var accessibilityLabel: Text {
        guard let engine = engines.defaultEngine else {
            return Text("No transcription engine", bundle: .module)
        }
        return Text("Default engine: \(engine.name), \(engine.model)", bundle: .module)
    }
}
