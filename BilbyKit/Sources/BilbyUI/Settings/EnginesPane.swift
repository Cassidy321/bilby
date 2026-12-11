import BilbyEngines
import SwiftUI

struct EnginesPane: View {
    let navigation: AppNavigation
    let engines: EnginesModel
    @State private var selection: UUID?
    @State private var adding = false
    @State private var removing: Engine?

    private var selected: Engine? {
        engines.settings.engines.first { $0.id == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.space3) {
            if engines.settings.isReadOnly {
                Caption("These settings come from a newer version of Bilby. Update Bilby to change them.")
            }
            HStack(alignment: .top, spacing: Spacing.space5) {
                list
                    .frame(width: 210)
                Group {
                    if let engine = selected {
                        EngineDetail(engines: engines, engine: engine)
                            .id(engine.id)
                    } else if engines.settings.engines.isEmpty {
                        Caption("Add an engine to send your audio to a transcription service.")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Caption("Choose an engine in the list.")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .disabled(engines.settings.isReadOnly)
            }
        }
        .padding(Spacing.space5)
        .onAppear {
            selection = selection ?? engines.defaultEngine?.id ?? engines.settings.engines.first?.id
            if navigation.addingEngine {
                navigation.addingEngine = false
                adding = true
            }
        }
        .onChange(of: navigation.addingEngine) { _, wanted in
            guard wanted else { return }
            navigation.addingEngine = false
            adding = true
        }
        .sheet(isPresented: $adding) {
            AddEngineSheet(engines: engines) { engine in
                selection = engine.id
            }
        }
        .alert(
            Text("Remove “\(removing?.name ?? "")”?", bundle: .module),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { engine in
            Button(role: .destructive) {
                remove(engine)
            } label: {
                Text("Remove", bundle: .module)
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", bundle: .module)
            }
        } message: { engine in
            let next = engines.settings.engines.first { $0.id != engine.id }
            if engines.defaultEngine?.id == engine.id, let next {
                Text(
                    "It's the last engine of the \(engines.account(for: engine)?.name ?? "") account: its key will be removed from your Keychain. \(next.name) will become the default engine.",
                    bundle: .module)
            } else {
                Text(
                    "It's the last engine of the \(engines.account(for: engine)?.name ?? "") account: its key will be removed from your Keychain.",
                    bundle: .module)
            }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(engines.settings.engines) { engine in
                    EngineRow(engines: engines, engine: engine)
                        .tag(engine.id)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onDeleteCommand {
                if let engine = selected, !engines.settings.isReadOnly { askToRemove(engine) }
            }
            Divider()
            HStack(spacing: 0) {
                Button {
                    adding = true
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                }
                .help(Text("Add an engine", bundle: .module))
                .accessibilityLabel(Text("Add an engine", bundle: .module))
                Divider()
                    .frame(height: 16)
                Button {
                    if let engine = selected { askToRemove(engine) }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 22)
                }
                .disabled(selected == nil)
                .help(Text("Remove the engine", bundle: .module))
                .accessibilityLabel(Text("Remove the engine", bundle: .module))
                Spacer()
            }
            .buttonStyle(.borderless)
            .disabled(engines.settings.isReadOnly)
        }
        .background(Color(.bg))
        .clipShape(.rect(cornerRadius: Radius.control))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.control)
                .strokeBorder(Color(.separator))
        }
    }

    private func askToRemove(_ engine: Engine) {
        if engines.removalDeletesKey(engine) {
            removing = engine
        } else {
            remove(engine)
        }
    }

    private func remove(_ engine: Engine) {
        let index = engines.settings.engines.firstIndex(of: engine) ?? 0
        engines.remove(engine)
        let rest = engines.settings.engines
        selection = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
    }
}

struct EngineRow: View {
    let engines: EnginesModel
    let engine: Engine
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let status = engines.status(of: engine)
        let isDefault = engines.defaultEngine?.id == engine.id
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.space1) {
                Text(engine.name)
                    .font(.bilbyBody.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isDefault {
                    Text("default", bundle: .module)
                        .font(.bilbySmall)
                        .foregroundStyle(Color(.text2))
                }
            }
            HStack(spacing: Spacing.space1) {
                if let short = status.shortText {
                    StatusSymbol(status: status, plain: prominence == .increased)
                    if case .warning = status {
                        Text("\(short) · \(engine.model)")
                    } else {
                        short
                    }
                } else {
                    Text(verbatim: "\(engines.account(for: engine)?.name ?? "") · \(engine.model)")
                }
            }
            .font(.bilbySmall)
            .foregroundStyle(prominence == .increased ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(.text2)))
            .lineLimit(1)
        }
        .padding(.vertical, 2)
        .help(Text(verbatim: "\(engine.name) · \(engines.account(for: engine)?.name ?? "") · \(engine.model)"))
        .accessibilityElement(children: .combine)
    }
}
