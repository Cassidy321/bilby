import AppKit
import BilbyEngines
import SwiftUI

struct EngineDetail: View {
    private enum Field: Hashable {
        case parameter(UUID)
        case addParameter
    }

    private static let ringMargin: CGFloat = 5

    let engines: EnginesModel
    let engine: Engine
    let navigation: AppNavigation
    @State private var draft: EngineDraft
    @State private var showsAdvanced = false
    @FocusState private var focus: Field?

    init(engines: EnginesModel, engine: Engine, navigation: AppNavigation) {
        self.engines = engines
        self.engine = engine
        self.navigation = navigation
        _draft = State(initialValue: EngineDraft(engine))
        _showsAdvanced = State(initialValue: navigation.editedEngine == engine.id)
    }

    private var account: Account? { engines.account(for: engine) }
    private var preset: Preset? { account.flatMap(engines.preset) }
    private var key: MaskedKey? { engines.keyEndings[engine.accountID].map { MaskedKey(ending: $0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                EngineHeader(engines: engines, engine: engine, navigation: navigation)
                Hairline()
                    .padding(.vertical, Spacing.space4)
                form
            }
            .padding(.top, Self.ringMargin)
            .padding(.horizontal, Self.ringMargin)
            .padding(.bottom, Spacing.space4)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .bottom) {
            if showsAdvanced {
                LinearGradient(
                    colors: [Color(.bgPanel).opacity(0), Color(.bgPanel)], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 18)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, -Self.ringMargin)
        .padding(.horizontal, -Self.ringMargin)
        .onChange(of: draft) {
            let edited = draft.applied(to: engine)
            if edited != engine { engines.update(edited) }
        }
        .onChange(of: engine) { _, engine in draft.follow(engine) }
    }

    private var reason: String? {
        navigation.editedEngine == engine.id ? navigation.editReason : nil
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reason {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StatusIcon(badge: .failure)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    Text(reason)
                        .textStyle(.small)
                        .foregroundStyle(Color(.text2))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.leading, FormLabelWidth.settings + Spacing.space3)
                .padding(.bottom, Spacing.space1)
                .accessibilityElement(children: .combine)
            }
            Group {
                FormRow(label: "Model:") {
                    SuggestionField(
                        label: localized("Model"), listLabel: localized("Models of this service"),
                        text: $draft.model, suggestions: preset?.models ?? [],
                        problem: draft.lacksModel ? localized("Enter the model’s name.") : nil)
                }
                FormRow(label: "Name:") {
                    InputField(
                        label: localized("Name"), text: $draft.name,
                        problem: draft.lacksName ? localized("Give this engine a name.") : nil)
                }
                FormRow(label: "API key:", speaksLabel: true) { keyRow }
            }
            .disabled(engines.settings.isReadOnly)
            DisclosureToggle(title: "Advanced", isExpanded: $showsAdvanced)
                .frame(width: FormLabelWidth.settings, alignment: .trailing)
                .padding(.top, Spacing.space2)
            if showsAdvanced {
                Group {
                    FormRow(label: "Parameters:", speaksLabel: true, spacing: 5) { parameters }
                    FormRow(label: "Upload limit:") { uploadLimit }
                }
                .disabled(engines.settings.isReadOnly)
            }
        }
    }

    @ViewBuilder
    private var keyRow: some View {
        let shared = engines.sharing(engine)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.space2) {
            if let key {
                Text(key.shown)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text))
                    .accessibilityLabel(key.spoken)
                keyButton("Change…")
            } else if let account, EngineClient.mayCarryKey(account.baseURL) {
                Text("None", bundle: .module)
                    .foregroundStyle(Color(.text2))
                keyButton("Add…")
            } else {
                Text("None, this server doesn’t ask for one", bundle: .module)
                    .foregroundStyle(Color(.text2))
            }
        }
        .textStyle(.body)
        if key != nil, !shared.isEmpty {
            Caption("Shared with \(shared.map(\.name).formatted(.list(type: .and)))")
        }
    }

    private func keyButton(_ title: LocalizedStringKey) -> some View {
        Button {
            navigation.open(.changeKey(engine.id))
        } label: {
            Text(title, bundle: .module)
        }
        .buttonStyle(.bilby(isSmall: true))
    }

    @ViewBuilder
    private var parameters: some View {
        ForEach($draft.parameters) { $parameter in
            HStack(spacing: Spacing.space1) {
                InputField(label: localized("Parameter name"), text: $parameter.name, width: FieldWidth.parameterName)
                    .focused($focus, equals: .parameter(parameter.id))
                InputField(
                    label: localized("Parameter value"), text: $parameter.value, width: FieldWidth.parameterValue)
                Button {
                    draft.parameters.removeAll { $0.id == parameter.id }
                    focus = .addParameter
                } label: {
                    Image(systemName: "minus")
                        .icon(IconSize.small, weight: .medium)
                }
                .buttonStyle(.bilbyIcon(width: 24, height: 24))
                .help(Text("Remove the parameter", bundle: .module))
                .accessibilityLabel(Text("Remove the parameter \(parameter.name)", bundle: .module))
            }
        }
        Button {
            let added = ParameterDraft()
            draft.parameters.append(added)
            Task { focus = .parameter(added.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .icon(IconSize.chevron, weight: .medium)
                Text("Add a Parameter", bundle: .module)
            }
        }
        .buttonStyle(.bilby(.quiet, isSmall: true))
        .focused($focus, equals: .addParameter)
    }

    @ViewBuilder
    private var uploadLimit: some View {
        let sizes: [Int?] = [nil, 25_000_000] + [engine.uploadLimit].filter { $0 != nil && $0 != 25_000_000 }
        SelectField(
            label: localized("Upload limit"),
            options: sizes.map { size in
                SelectOption(
                    value: size,
                    title: size.map { Int64($0).formatted(.byteCount(style: .file)) } ?? localized("No limit"))
            }, selection: $draft.uploadLimit, width: FieldWidth.narrow)
        Caption(
            draft.uploadLimit == nil ? "The audio goes in one upload." : "Longer audio is split at a silence.")
    }
}

private struct EngineHeader: View {
    let engines: EnginesModel
    let engine: Engine
    let navigation: AppNavigation
    @FocusState private var testIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.space1) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.space2) {
                    title
                        .fixedSize()
                    Spacer(minLength: 0)
                    actions
                }
                VStack(alignment: .leading, spacing: Spacing.space2) {
                    title
                        .frame(height: ControlHeight.regular)
                    actions
                }
            }
            .padding(.trailing, 28)
            EngineStatusLine(status: engines.status(of: engine))
                .padding(.top, 2)
            if let route {
                Text(route.sentence)
                    .textStyle(.body)
                    .foregroundStyle(Color(.text2))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(route.spoken)
                    .padding(.top, 6)
            }
        }
    }

    private var title: some View {
        Text(engine.name)
            .textStyle(.heading)
            .foregroundStyle(Color(.text))
            .lineLimit(1)
            .help(engine.name)
            .accessibilityAddTraits(.isHeader)
    }

    private var actions: some View {
        HStack(spacing: Spacing.space2) {
            if engines.defaultEngine?.id != engine.id {
                Button {
                    engines.makeDefault(engine)
                    testIsFocused = true
                } label: {
                    Text("Use as Default", bundle: .module)
                }
                .buttonStyle(.bilby)
                .disabled(engines.settings.isReadOnly)
            }
            if engines.status(of: engine).isKeyRefused {
                Button {
                    navigation.open(.changeKey(engine.id))
                } label: {
                    Text("Change Key…", bundle: .module)
                }
                .buttonStyle(.bilby)
                .disabled(engines.settings.isReadOnly)
            }
            TestButton(engines: engines, engine: engine)
                .focused($testIsFocused)
        }
        .onChange(of: engines.status(of: engine).isKeyRefused) { wasRefused, isRefused in
            if wasRefused, !isRefused { testIsFocused = true }
        }
    }

    private var route: AudioRoute? {
        engines.account(for: engine).map { account in
            AudioRoute(
                account: account, keyEnding: engines.keyEndings[account.id],
                needsKey: engines.preset(for: account)?.needsKey ?? false)
        }
    }
}

private struct TestButton: View {
    let engines: EnginesModel
    let engine: Engine

    var body: some View {
        let isTesting = engines.status(of: engine).isTesting
        Button {
            guard !NSApp.currentEvent.isSecondClick else { return }
            if isTesting {
                engines.cancelTest(engine)
            } else {
                engines.test(engine)
            }
        } label: {
            ZStack {
                Text("Test", bundle: .module)
                    .opacity(isTesting ? 0 : 1)
                Text("Cancel", bundle: .module)
                    .opacity(isTesting ? 1 : 0)
            }
        }
        .buttonStyle(.bilby)
        .accessibilityLabel(Text(isTesting ? "Cancel" : "Test", bundle: .module))
    }
}

private struct EngineStatusLine: View {
    let status: EngineStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let badge = status.badge {
                    StatusIcon(badge: badge)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                }
                status.text
                    .textStyle(.body)
                    .foregroundStyle(Color(.text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .testing(let host) = status {
                Caption("3 s of synthetic voice sent to \(host)")
            } else if let date = status.date {
                TimelineView(.everyMinute) { context in
                    Text(Self.tested(date, now: context.date))
                        .textStyle(.small)
                        .foregroundStyle(Color(.text2))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func tested(_ date: Date, now: Date) -> String {
        let age = now.timeIntervalSince(date)
        guard age >= 60 else { return localized("Tested just now") }
        let style = Date.RelativeFormatStyle(presentation: .named, unitsStyle: age < 86_400 ? .abbreviated : .wide)
        return localized("Tested \(date.formatted(style))")
    }
}
