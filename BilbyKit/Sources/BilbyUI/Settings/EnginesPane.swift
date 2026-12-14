import BilbyEngines
import SwiftUI

struct EnginesPane: View {
    let navigation: AppNavigation
    let meetings: MeetingsModel

    private var engines: EnginesModel { meetings.engines }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.space3) {
            if engines.settings.isReadOnly {
                Caption("These settings come from a newer version of Bilby. Update Bilby to change them.")
                    .padding(.trailing, Spacing.space6)
            }
            HStack(alignment: .top, spacing: 20) {
                EngineList(navigation: navigation, meetings: meetings)
                    .frame(width: PanelSize.engineList)
                if let engine = engines.selectedEngine {
                    EngineDetail(engines: engines, engine: engine, navigation: navigation)
                        .id(engine.id)
                } else {
                    placeholder
                }
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, Spacing.space5)
    }

    private var placeholder: some View {
        VStack(spacing: 14) {
            Text("Add an engine to send your audio to a transcription service.", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
                .multilineTextAlignment(.center)
            Button(action: navigation.addEngine) {
                Text("Add an Engine…", bundle: .module)
            }
            .buttonStyle(.bilby(.primary))
            .disabled(engines.settings.isReadOnly)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EngineList: View {
    let navigation: AppNavigation
    let meetings: MeetingsModel

    private var engines: EnginesModel { meetings.engines }
    private var canEdit: Bool { !engines.settings.isReadOnly }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    SelectionList(
                        label: localized("Engines, grouped by account"), ids: engines.engines.map(\.id),
                        selection: Binding {
                            engines.selectedEngine?.id
                        } set: {
                            engines.selectedID = $0
                        },
                        spoken: spoken,
                        delete: removeSelected
                    ) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(engines.accountsWithEngines, id: \.account.id) { group in
                                header(group.account)
                                    .padding(.top, group.account.id == engines.settings.accounts.first?.id ? 0 : 5)
                                ForEach(group.engines) { engine in
                                    EngineRow(engines: engines, engine: engine)
                                        .id(engine.id)
                                }
                            }
                        }
                        .padding(5)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: engines.selectedEngine?.id) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
            .frame(maxHeight: .infinity)
            Hairline()
            HStack(spacing: 2) {
                listButton("plus", label: "Add an engine", action: navigation.addEngine)
                    .disabled(!canEdit)
                listButton("minus", label: "Remove the engine", action: removeSelected)
                    .disabled(!canEdit || engines.selectedEngine == nil)
                Spacer()
            }
            .padding(3)
        }
        .background(Color(.bgSunken))
        .clipShape(.rect(cornerRadius: Radius.row))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.row)
                .strokeBorder(Color(.separator))
                .allowsHitTesting(false)
        }
    }

    private func spoken(_ id: UUID) -> String {
        guard let engine = engines.engines.first(where: { $0.id == id }) else { return "" }
        let role = engines.defaultEngine?.id == id ? localized("default") : nil
        let detail = engines.status(of: engine).problem ?? engine.model
        return [engine.name, role, detail].compactMap { $0 }.joined(separator: ", ")
    }

    private func header(_ account: Account) -> some View {
        let key = engines.keyEndings[account.id].map { MaskedKey(ending: $0) }
        let needsKey = engines.preset(for: account)?.needsKey ?? false
        let place = needsKey ? localized("no key") : account.host == account.name ? nil : account.host
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.space2) {
            Text(account.name)
                .textStyle(.smallStrong)
                .foregroundStyle(Color(.text2))
                .lineLimit(1)
            Spacer(minLength: 0)
            if let detail = key?.shown ?? place {
                Text(detail)
                    .textStyle(.small)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text3))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, Spacing.space1)
        .padding(.bottom, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([account.name, key?.spoken ?? place].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isHeader)
    }

    private func listButton(
        _ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .icon(IconSize.small, weight: .medium)
        }
        .buttonStyle(.bilbyIcon(width: 24, height: 22))
        .help(Text(label, bundle: .module))
        .accessibilityLabel(Text(label, bundle: .module))
    }

    private func removeSelected() {
        guard canEdit, let engine = engines.selectedEngine else { return }
        if meetings.needsConfirmation(toRemove: engine) {
            navigation.open(.removeEngine(engine.id))
        } else {
            meetings.remove(engine)
        }
    }
}

private struct EngineRow: View {
    let engines: EnginesModel
    let engine: Engine

    var body: some View {
        let status = engines.status(of: engine)
        let isDefault = engines.defaultEngine?.id == engine.id
        SelectableRow(
            isSelected: engines.selectedEngine?.id == engine.id, radius: Radius.control,
            select: { engines.selectedID = engine.id }
        ) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(engine.name)
                        .textStyle(.strong)
                        .foregroundStyle(Color(.text))
                        .lineLimit(1)
                    if isDefault {
                        Text("default", bundle: .module)
                            .textStyle(.small)
                            .foregroundStyle(Color(.text2))
                            .fixedSize()
                    }
                }
                HStack(spacing: 5) {
                    if let badge = status.badge {
                        StatusIcon(badge: badge)
                    }
                    Text(status.problem ?? engine.model)
                        .textStyle(.small)
                        .foregroundStyle(Color(.text2))
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
        }
        .help("\(engine.name) · \(engine.model)")
    }
}
