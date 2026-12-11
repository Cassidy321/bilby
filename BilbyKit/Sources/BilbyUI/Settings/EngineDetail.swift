import BilbyEngines
import SwiftUI

struct EngineDetail: View {
    let engines: EnginesModel
    let engine: Engine
    @State private var name: String
    @State private var model: String
    @State private var parameters: [ParameterDraft]
    @State private var uploadLimit: Int?
    @State private var showsAdvanced = false
    @State private var changingKey = false

    init(engines: EnginesModel, engine: Engine) {
        self.engines = engines
        self.engine = engine
        _name = State(initialValue: engine.name)
        _model = State(initialValue: engine.model)
        _parameters = State(initialValue: engine.parameters.map(ParameterDraft.init))
        _uploadLimit = State(initialValue: engine.uploadLimit)
    }

    private var account: Account? { engines.account(for: engine) }
    private var isDefault: Bool { engines.defaultEngine?.id == engine.id }

    var body: some View {
        ScrollView {
            Form {
                LabeledContent {
                    Text(account.map { "\($0.name) · \($0.host)" } ?? "")
                        .textSelection(.enabled)
                } label: {
                    Text("Account:", bundle: .module)
                }
                LabeledContent {
                    keyRow
                } label: {
                    Text("API key:", bundle: .module)
                }
                LabeledContent {
                    ModelField(model: $model, suggestions: account.flatMap(engines.preset)?.models ?? [])
                } label: {
                    Text("Model:", bundle: .module)
                }
                LabeledContent {
                    TextField(text: $name) { Text("Name", bundle: .module) }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                } label: {
                    Text("Name:", bundle: .module)
                }
                LabeledContent {
                    statusRow
                } label: {
                    Text("Status:", bundle: .module)
                }
                .padding(.top, Spacing.space3)
                LabeledContent {
                    defaultRow
                } label: {
                    Text(verbatim: "")
                }
                LabeledContent {
                    Button {
                        withAnimation(.snappy(duration: 0.15)) { showsAdvanced.toggle() }
                    } label: {
                        Label {
                            Text("Advanced", bundle: .module)
                        } icon: {
                            Image(systemName: "chevron.right")
                                .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(.text2))
                    .accessibilityValue(Text(showsAdvanced ? "Shown" : "Hidden", bundle: .module))
                } label: {
                    Text(verbatim: "")
                }
                .padding(.top, Spacing.space3)
                if showsAdvanced {
                    LabeledContent {
                        ParametersEditor(parameters: $parameters)
                    } label: {
                        Text("Parameters:", bundle: .module)
                    }
                    LabeledContent {
                        uploadLimitRow
                    } label: {
                        Text("Upload limit:", bundle: .module)
                    }
                }
            }
            .formStyle(.columns)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: name) { save() }
        .onChange(of: model) { save() }
        .onChange(of: parameters) { save() }
        .onChange(of: uploadLimit) { save() }
        .sheet(isPresented: $changingKey) {
            KeySheet(engines: engines, engine: engine)
        }
    }

    @ViewBuilder
    private var keyRow: some View {
        let ending = engines.keyEndings[engine.accountID]
        let shared = engines.sharing(engine)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.space2) {
                if let ending {
                    Text(verbatim: "•••• \(ending)")
                        .monospacedDigit()
                        .accessibilityLabel(Text("Key ending in \(ending)", bundle: .module))
                    Button {
                        changingKey = true
                    } label: {
                        Text("Change…", bundle: .module)
                    }
                } else if let account, EngineClient.mayCarryKey(account.baseURL) {
                    Text("None", bundle: .module)
                        .foregroundStyle(Color(.text2))
                    Button {
                        changingKey = true
                    } label: {
                        Text("Add…", bundle: .module)
                    }
                } else {
                    Text("None, this server doesn't ask for one", bundle: .module)
                        .foregroundStyle(Color(.text2))
                }
            }
            if ending != nil, !shared.isEmpty {
                Caption("Shared with \(shared.map(\.name).formatted(.list(type: .and)))")
            }
        }
    }

    private var statusRow: some View {
        let status = engines.status(of: engine)
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.space3) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.space1) {
                    if case .testing = status {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        StatusSymbol(status: status)
                    }
                    status.text
                        .fixedSize(horizontal: false, vertical: true)
                }
                switch status {
                case .testing(let host):
                    Caption("3 s of synthetic voice sent to \(host)")
                case .ok, .warning, .failure:
                    if let date = status.date {
                        Text("Tested \(date, format: .relative(presentation: .named))", bundle: .module)
                            .font(.bilbySmall)
                            .foregroundStyle(Color(.text2))
                    }
                case .untested:
                    EmptyView()
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button {
                engines.test(engine)
            } label: {
                Text("Test", bundle: .module)
            }
            .disabled(status == .testing(host: account?.host ?? ""))
        }
    }

    @ViewBuilder
    private var defaultRow: some View {
        if isDefault {
            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text("Default engine", bundle: .module)
                } icon: {
                    Image(systemName: "checkmark")
                }
                Caption("Used when you drop a file on Bilby.")
                    .padding(.leading, 22)
            }
        } else {
            Button {
                engines.makeDefault(engine)
            } label: {
                Text("Use as default", bundle: .module)
            }
        }
    }

    private var uploadLimitRow: some View {
        let options: [Int?] = [nil, 25_000_000] + ([uploadLimit].filter { $0 != nil && $0 != 25_000_000 })
        return VStack(alignment: .leading, spacing: 2) {
            Picker(selection: $uploadLimit) {
                ForEach(options, id: \.self) { option in
                    if let option {
                        Text(Int64(option).formatted(.byteCount(style: .file))).tag(option)
                    } else {
                        Text("No limit", bundle: .module).tag(option)
                    }
                }
            } label: {
                Text("Upload limit", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
            Caption(
                uploadLimit == nil
                    ? "The audio goes in one upload."
                    : "Longer audio is split at a silence.")
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedModel = model.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty, !trimmedModel.isEmpty else { return }
        var edited = engine
        edited.name = trimmedName
        edited.model = trimmedModel
        edited.parameters = parameters.compactMap(\.parameter)
        edited.uploadLimit = uploadLimit
        guard edited != engine else { return }
        engines.update(edited)
    }
}

struct ParameterDraft: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var value: String

    init(name: String = "", value: String = "") {
        self.name = name
        self.value = value
    }

    init(_ parameter: Parameter) {
        self.init(name: parameter.name, value: parameter.value)
    }

    var parameter: Parameter? {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : Parameter(name, value)
    }
}

struct ParametersEditor: View {
    @Binding var parameters: [ParameterDraft]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.space1) {
            ForEach($parameters) { $parameter in
                HStack(spacing: Spacing.space1) {
                    TextField(text: $parameter.name) { Text("Name", bundle: .module) }
                        .labelsHidden()
                        .frame(width: 170)
                    TextField(text: $parameter.value) { Text("Value", bundle: .module) }
                        .labelsHidden()
                        .frame(width: 110)
                    Button {
                        parameters.removeAll { $0.id == parameter.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(Text("Remove the parameter", bundle: .module))
                    .accessibilityLabel(Text("Remove the parameter", bundle: .module))
                }
                .font(.system(size: 12).monospaced())
            }
            Button {
                parameters.append(ParameterDraft())
            } label: {
                Label {
                    Text("Add a parameter", bundle: .module)
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .buttonStyle(.borderless)
        }
    }
}

struct ModelField: View {
    @Binding var model: String
    let suggestions: [String]

    var body: some View {
        HStack(spacing: Spacing.space1) {
            TextField(text: $model) { Text("Model", bundle: .module) }
                .labelsHidden()
                .frame(maxWidth: 260)
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) { model = suggestion }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(Text("Models of this service", bundle: .module))
                .accessibilityLabel(Text("Models of this service", bundle: .module))
            }
        }
    }
}
