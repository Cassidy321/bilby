import BilbyEngines
import SwiftUI

struct AddEngineSheet: View {
    enum Service: CaseIterable, Hashable {
        case mistral
        case groq
        case network
        case other

        var presetID: String? {
            switch self {
            case .mistral: "mistral"
            case .groq: "groq"
            case .network: "local"
            case .other: nil
            }
        }

        var title: String {
            switch self {
            case .mistral: localized("Mistral")
            case .groq: localized("Groq")
            case .network: localized("Server on your network")
            case .other: localized("Other service")
            }
        }

        var asksForAddress: Bool { self == .network || self == .other }
    }

    private enum Field: Hashable {
        case address
        case key
        case model
    }

    let meetings: MeetingsModel
    let navigation: AppNavigation
    @State private var service = Service.mistral
    @State private var address = ""
    @State private var accountID: UUID?
    @State private var key = ""
    @State private var model = ""
    @State private var name = ""
    @State private var nameEdited = false
    @FocusState private var focus: Field?
    @Environment(\.openURL) private var openURL

    private var engines: EnginesModel { meetings.engines }
    private var awaiting: [UUID] { navigation.meetingsAwaitingEngine }

    private var preset: Preset? {
        service.presetID.flatMap { id in engines.presets.first { $0.id == id } }
    }

    private var parametersPreset: Preset? {
        preset ?? engines.presets.first { $0.id == "local" }
    }

    private var baseURL: URL? {
        if let preset, service != .network { return preset.baseURL }
        return EngineAddress(address).url
    }

    private var addressProblem: String? {
        guard !address.isEmpty else { return nil }
        return switch EngineAddress(address) {
        case .usable: nil
        case .incomplete: localized("Enter the full address, starting with https:// or http://.")
        case .holdsPassword: localized("Remove the name and password from the address: they would not be kept secret.")
        }
    }

    private var existingAccounts: [Account] {
        guard let baseURL else { return [] }
        return engines.settings.accounts.filter { $0.serves(baseURL) }
    }

    private var existingAccount: Account? {
        existingAccounts.first { $0.id == accountID }
    }

    private var asksForKey: Bool {
        guard service != .network else { return false }
        guard let existingAccount else { return true }
        return engines.keyEndings[existingAccount.id] == nil
    }

    private var keyRequired: Bool {
        asksForKey && (preset?.needsKey ?? false)
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var keyWouldLeakInClear: Bool {
        guard let baseURL, asksForKey, !trimmedKey.isEmpty else { return false }
        return !EngineClient.mayCarryKey(baseURL)
    }

    private var isValid: Bool {
        baseURL != nil && !model.trimmingCharacters(in: .whitespaces).isEmpty
            && !name.trimmingCharacters(in: .whitespaces).isEmpty && (!keyRequired || !trimmedKey.isEmpty)
            && !keyWouldLeakInClear
    }

    private var usualName: String { preset?.name(for: model) ?? model }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(text: Text("Add an engine", bundle: .module))
                .padding(.bottom, SheetSize.titleGap)
            VStack(alignment: .leading, spacing: Spacing.space3) {
                FormRow(label: "Service") {
                    SelectField(
                        label: localized("Service"),
                        options: Service.allCases.map { SelectOption(value: $0, title: $0.title) },
                        selection: Binding {
                            service
                        } set: {
                            choose($0)
                        })
                }
                if service.asksForAddress {
                    FormRow(label: "Address") { addressField }
                }
                if let baseURL, !existingAccounts.isEmpty {
                    FormRow(label: "Account") { accountField(baseURL) }
                }
                if asksForKey {
                    FormRow(label: "API key", spacing: SheetSize.captionGap) { keyField }
                }
                FormRow(label: "Model") {
                    SuggestionField(
                        label: localized("Model"), listLabel: localized("Models of this service"), text: $model,
                        suggestions: preset?.models ?? [], prompt: "whisper-large-v3"
                    )
                    .focused($focus, equals: .model)
                }
                FormRow(label: "Name") {
                    InputField(label: localized("Name"), text: $name)
                }
            }
            SheetActions(
                confirmTitle: Text(awaiting.isEmpty ? "Add and Test" : "Add and Transcribe", bundle: .module),
                isEnabled: isValid, cancel: navigation.cancelDialog, confirm: add)
        }
        .sheetFrame(width: PanelSize.addSheet)
        .onAppear { choose(service) }
        .onChange(of: address) { accountID = existingAccounts.first?.id }
        .onChange(of: model) {
            if !nameEdited { name = usualName }
        }
        .onChange(of: name) {
            if name != usualName { nameEdited = true }
        }
    }

    private var addressField: some View {
        InputField(
            label: localized("Address"), text: $address,
            prompt: service == .network ? "http://192.168.1.40:8000/v1" : "https://api.example.com/v1",
            problem: addressProblem
        )
        .focused($focus, equals: .address)
    }

    private func accountField(_ baseURL: URL) -> some View {
        let accounts = existingAccounts.map { account in
            let key = engines.keyEndings[account.id].map { MaskedKey(ending: $0) }
            return SelectOption(
                value: Optional(account.id),
                title: key.map { "\(account.name) (\($0.shown))" } ?? account.name,
                spokenTitle: key.map { "\(account.name), \($0.spoken)" })
        }
        let newAccount = SelectOption(
            value: UUID?.none, title: localized("New account · \(baseURL.host() ?? "")"), startsSection: true)
        return SelectField(
            label: localized("Account"), options: accounts + [newAccount],
            selection: Binding {
                accountID
            } set: { id in
                accountID = id
                if asksForKey { focusSoon(.key) }
            })
    }

    @ViewBuilder
    private var keyField: some View {
        InputField(
            label: localized("API key"), text: $key, isSecret: true,
            problem: keyWouldLeakInClear ? localized("A key is only sent over HTTPS or to this Mac.") : nil
        )
        .focused($focus, equals: .key)
        if !keyWouldLeakInClear {
            KeychainCaption(
                service == .other
                    ? "Stored in your Mac’s Keychain. Leave empty if the service doesn’t ask for one."
                    : "Stored in your Mac’s Keychain.")
        }
        if let page = preset?.keyPage {
            Button {
                openURL(page)
            } label: {
                Text("Where to find my \(preset?.name ?? "") key ↗", bundle: .module)
            }
            .buttonStyle(.bilbyLink)
            .accessibilityLabel(Text("Where to find my \(preset?.name ?? "") key", bundle: .module))
            .accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(.isLink)
        }
    }

    private func choose(_ service: Service) {
        self.service = service
        address = service == .network ? (preset?.baseURL.absoluteString ?? "") : ""
        accountID = existingAccounts.first?.id
        key = ""
        nameEdited = false
        model = unusedModel ?? preset?.models.first ?? ""
        name = usualName
        focusSoon(service.asksForAddress ? .address : asksForKey ? .key : .model)
    }

    private var unusedModel: String? {
        let used = engines.settings.engines.filter { $0.accountID == accountID }.map(\.model)
        return preset?.models.first { !used.contains($0) }
    }

    private func focusSoon(_ field: Field?) {
        DispatchQueue.main.async { focus = field }
    }

    private func add() {
        guard isValid, let baseURL else { return }
        let account: Account
        if let existingAccount {
            account = existingAccount
        } else if service == .network {
            account = Account(name: String(localized: "Local network", bundle: .module), baseURL: baseURL)
        } else {
            account = Account(name: preset?.name ?? baseURL.host() ?? baseURL.absoluteString, baseURL: baseURL)
        }
        let engine = Engine(
            name: name.trimmingCharacters(in: .whitespaces),
            accountID: account.id,
            model: model.trimmingCharacters(in: .whitespaces),
            parameters: parametersPreset?.parameters ?? [],
            uploadLimit: preset?.uploadLimit)
        engines.add(engine, account: account, key: asksForKey ? trimmedKey : nil, testing: awaiting.isEmpty)
        meetings.transcribe(awaiting, with: engine)
        navigation.finishDialog()
    }
}
