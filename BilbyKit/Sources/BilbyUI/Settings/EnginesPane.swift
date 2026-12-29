import BilbyEngines
import SwiftUI

struct EnginesPane: View {
    let navigation: AppNavigation
    let meetings: MeetingsModel

    private var engines: EnginesModel { meetings.engines }

    var body: some View {
        HStack(spacing: 0) {
            if !engines.engines.isEmpty {
                EngineList(navigation: navigation, meetings: meetings)
                    .frame(width: PanelSize.engineList)
                Hairline(axis: .vertical)
            }
            VStack(alignment: .leading, spacing: 0) {
                if engines.settings.isReadOnly {
                    Caption("These settings come from a newer version of Bilby. Update Bilby to change them.")
                        .padding(.trailing, SettingsSize.closeRoom)
                        .padding(.horizontal, SettingsSize.engineSide)
                        .padding(.top, SettingsSize.engineTop)
                }
                if let engine = engines.selectedEngine {
                    EngineDetail(engines: engines, engine: engine, navigation: navigation)
                        .id(engine.id)
                    EngineFooter(meetings: meetings, engine: engine, navigation: navigation)
                } else {
                    placeholder
                }
            }
        }
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add an engine to send your audio to a transcription service.", bundle: .module)
                .textStyle(.body)
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, SettingsSize.closeRoom)
            Button(action: navigation.addEngine) {
                Text("Add an Engine…", bundle: .module)
            }
            .buttonStyle(.bilby(.primary))
            .disabled(engines.settings.isReadOnly)
        }
        .padding(.vertical, SettingsSize.engineTop)
        .padding(.horizontal, SettingsSize.engineSide)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct EngineList: View {
    let navigation: AppNavigation
    let meetings: MeetingsModel

    private var engines: EnginesModel { meetings.engines }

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
                        delete: { meetings.removeSelectedEngine(navigation) }
                    ) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(engines.accountsWithEngines, id: \.account.id) { group in
                                header(group.account)
                                    .padding(
                                        .top, group.account.id == engines.accountsWithEngines.first?.account.id ? 0 : 10
                                    )
                                ForEach(group.engines) { engine in
                                    EngineRow(engines: engines, engine: engine)
                                        .id(engine.id)
                                }
                            }
                        }
                        .padding(.horizontal, Spacing.space2)
                        .padding(.top, SettingsSize.columnTop)
                        .padding(.bottom, Spacing.space2)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: engines.selectedEngine?.id) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
            .frame(maxHeight: .infinity)
            Button(action: navigation.addEngine) {
                Text("Add an Engine…", bundle: .module)
            }
            .buttonStyle(.bilby(fillsWidth: true))
            .disabled(engines.settings.isReadOnly)
            .padding(.horizontal, Spacing.space2)
            .padding(.top, Spacing.space2)
            .padding(.bottom, SheetSize.bottom)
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
                .foregroundStyle(Color(.text))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail = key?.shown ?? place {
                Text(detail)
                    .textStyle(.small)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text3))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, Spacing.space1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([account.name, key?.spoken ?? place].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isHeader)
    }
}

private struct EngineRow: View {
    let engines: EnginesModel
    let engine: Engine

    var body: some View {
        let status = engines.status(of: engine)
        let isDefault = engines.defaultEngine?.id == engine.id
        SelectableRow(
            isSelected: engines.selectedEngine?.id == engine.id,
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
                        StatusIcon(badge: badge, side: IconSize.small)
                    }
                    Text(status.problem ?? engine.model)
                        .textStyle(.small)
                        .foregroundStyle(Color(.text2))
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
        }
        .help("\(engine.name) · \(engine.model)")
    }
}
