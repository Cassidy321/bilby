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

        var title: LocalizedStringKey {
            switch self {
            case .mistral: "Mistral"
            case .groq: "Groq"
            case .network: "Server on your network"
            case .other: "Other"
            }
        }
    }

    private enum Field: Hashable {
        case address
        case key
    }

    let engines: EnginesModel
    let added: (Engine) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var service = Service.mistral
    @State private var address = ""
    @State private var accountID: UUID?
    @State private var key = ""
    @State private var model = ""
    @State private var name = ""
    @State private var nameEdited = false
    @FocusState private var focus: Field?

    private var preset: Preset? {
        service.presetID.flatMap { id in engines.presets.first { $0.id == id } }
    }

    private var parametersPreset: Preset? {
        preset ?? engines.presets.first { $0.id == "local" }
    }

    private var baseURL: URL? {
        if let preset, service != .network { return preset.baseURL }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)),
            ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false
        else { return nil }
        return url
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

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.space4) {
            Text("Add an engine", bundle: .module)
                .font(.bilbySection)
                .accessibilityAddTraits(.isHeader)
            Form {
                LabeledContent {
                    Picker(selection: $service) {
                        ForEach(Service.allCases, id: \.self) { service in
                            Text(service.title, bundle: .module).tag(service)
                        }
                    } label: {
                        Text("Service", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    FieldLabel("Service:")
                }
                if service == .network || service == .other {
                    LabeledContent {
                        VStack(alignment: .leading, spacing: 2) {
                            TextField(text: $address, prompt: addressPrompt) { Text("Address", bundle: .module) }
                                .labelsHidden()
                                .frame(width: FieldWidth.regular)
                                .focused($focus, equals: .address)
                            if !address.isEmpty, baseURL == nil {
                                Caption("Enter the full address, starting with https:// or http://.")
                            }
                        }
                    } label: {
                        FieldLabel("Address:")
                    }
                }
                if !existingAccounts.isEmpty {
                    LabeledContent {
                        Picker(selection: $accountID) {
                            ForEach(existingAccounts) { account in
                                Text(accountTitle(account)).tag(Optional(account.id))
                            }
                            Text("New account · \(baseURL?.host() ?? "")", bundle: .module).tag(UUID?.none)
                        } label: {
                            Text("Account", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                    } label: {
                        FieldLabel("Account:")
                    }
                }
                if asksForKey {
                    LabeledContent {
                        VStack(alignment: .leading, spacing: 2) {
                            SecureField(text: $key) { Text("API key", bundle: .module) }
                                .labelsHidden()
                                .frame(width: FieldWidth.regular)
                                .focused($focus, equals: .key)
                            keyCaption
                        }
                    } label: {
                        FieldLabel("API key:")
                    }
                }
                LabeledContent {
                    ModelField(model: $model, suggestions: preset?.models ?? [], prompt: "whisper-large-v3")
                } label: {
                    FieldLabel("Model:")
                }
                LabeledContent {
                    TextField(text: $name) { Text("Name", bundle: .module) }
                        .labelsHidden()
                        .frame(width: FieldWidth.regular)
                } label: {
                    FieldLabel("Name:")
                }
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    add()
                } label: {
                    Text("Add and Test", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(Spacing.space5)
        .frame(width: 460)
        .onAppear { choose(service) }
        .onChange(of: service) { _, service in choose(service) }
        .onChange(of: address) { accountID = existingAccounts.first?.id }
        .onChange(of: accountID) {
            if asksForKey, focus != .address { focusSoon(.key) }
        }
        .onChange(of: model) { _, model in
            if !nameEdited { name = preset?.name(for: model) ?? model }
        }
        .onChange(of: name) { _, name in
            if name != (preset?.name(for: model) ?? model) { nameEdited = true }
        }
    }

    private var addressPrompt: Text {
        service == .network
            ? Text(verbatim: "http://192.168.1.40:8000/v1") : Text(verbatim: "https://api.example.com/v1")
    }

    @ViewBuilder
    private var keyCaption: some View {
        if keyWouldLeakInClear {
            Caption("A key is only sent over HTTPS or to this Mac.")
        } else if let page = preset?.keyPage {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.space1) {
                    keyStorage(page)
                }
                VStack(alignment: .leading, spacing: 2) {
                    keyStorage(page)
                }
            }
        } else if service == .other {
            Caption("Stored in your Mac's Keychain. Leave empty if the service doesn't ask for one.")
        } else {
            Caption("Stored in your Mac's Keychain.")
        }
    }

    @ViewBuilder
    private func keyStorage(_ page: URL) -> some View {
        Text("Stored in your Mac's Keychain.", bundle: .module)
            .font(.bilbySmall)
            .foregroundStyle(Color(.text2))
            .fixedSize()
        Link(destination: page) {
            Text("Where to find my \(preset?.name ?? "") key ↗", bundle: .module)
                .font(.bilbySmall)
        }
        .fixedSize()
    }

    private func accountTitle(_ account: Account) -> String {
        guard let ending = engines.keyEndings[account.id] else { return account.name }
        return "\(account.name) (•••• \(ending))"
    }

    private func choose(_ service: Service) {
        address = service == .network ? (preset?.baseURL.absoluteString ?? "") : ""
        accountID = existingAccounts.first?.id
        key = ""
        nameEdited = false
        model = preset?.models.first ?? ""
        name = preset?.name(for: model) ?? model
        focusSoon(service == .network || service == .other ? .address : asksForKey ? .key : nil)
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
        added(engines.add(engine, account: account, key: asksForKey ? trimmedKey : nil))
        dismiss()
    }
}
