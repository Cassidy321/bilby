import BilbyCore
import BilbyEngines
import Foundation
import Observation
import os

enum FailureCause: Equatable {
    case key(account: UUID)
    case settings(engine: UUID)
}

@MainActor
@Observable
public final class EnginesModel {
    public private(set) var settings = EngineSettings()
    public private(set) var isLoaded = false
    private(set) var keyEndings: [UUID: String] = [:]
    private(set) var tests: [UUID: EngineTestResult] = [:]
    private var runs: [UUID: Task<Void, Never>] = [:]
    var selectedID: UUID?
    var failure: String?
    let presets: [Preset]
    @ObservationIgnored var causeChanged: ((FailureCause) -> Void)?

    private let registry: EngineRegistry
    private let tester: EngineTester
    private let defaults: UserDefaults
    private let sample: URL
    private var pending: Task<Void, Never>?
    private var pendingCount = 0
    private var needsReload = false
    private var setAside: [UUID: SetAsideResult] = [:]
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "engines")

    private static let testsKey = "engineTests"

    public init(
        registry: EngineRegistry = EngineRegistry(),
        tester: EngineTester = EngineTester(),
        defaults: UserDefaults = .standard,
        sample: URL = .temporaryDirectory.appending(path: "bilby-test-sample.m4a")
    ) {
        self.registry = registry
        self.tester = tester
        self.defaults = defaults
        self.sample = sample
        presets = (try? Preset.bundled()) ?? []
    }

    public var defaultEngine: Engine? { settings.defaultEngine }

    var selectedEngine: Engine? {
        settings.engines.first { $0.id == selectedID } ?? defaultEngine ?? settings.engines.first
    }

    var accountsWithEngines: [(account: Account, engines: [Engine])] {
        settings.accounts.compactMap { account in
            let engines = settings.engines(using: account)
            return engines.isEmpty ? nil : (account, engines)
        }
    }

    var engines: [Engine] { accountsWithEngines.flatMap(\.engines) }

    var testing: Set<UUID> { Set(runs.keys) }

    public func load() async {
        defer { isLoaded = true }
        do {
            settings = try await registry.settings()
        } catch {
            logger.error("Engine settings unreadable: \(error)")
            failure = String(
                localized: "Bilby couldn’t read your engines: \(error.localizedDescription)", bundle: .module)
            return
        }
        let known = Set(settings.engines.map(\.id))
        tests = savedTests().filter { known.contains($0.key) }
        keyEndings = await readKeyEndings()
        do {
            try await registry.pruneOrphanKeys()
        } catch {
            logger.error("Orphan keys not pruned: \(error)")
        }
    }

    private func readKeyEndings() async -> [UUID: String] {
        var endings: [UUID: String] = [:]
        for account in settings.accounts {
            do {
                if let key = try await registry.key(for: account) {
                    endings[account.id] = MaskedKey.ending(of: key)
                }
            } catch {
                logger.error("Key of account \(account.id, privacy: .public) unreadable: \(error)")
            }
        }
        return endings
    }

    func account(for engine: Engine) -> Account? {
        settings.account(for: engine)
    }

    func preset(for account: Account) -> Preset? {
        Preset.matching(account, in: presets)
    }

    func sharing(_ engine: Engine) -> [Engine] {
        settings.engines.filter { $0.accountID == engine.accountID && $0.id != engine.id }
    }

    func removalDeletesKey(_ engine: Engine) -> Bool {
        sharing(engine).isEmpty && keyEndings[engine.accountID] != nil
    }

    func engine(_ id: UUID?) -> Engine? {
        settings.engines.first { $0.id == id }
    }

    func separatesVoices(_ engine: Engine) -> Bool {
        if case .answered(_, speakers: true) = tests[engine.id]?.outcome { return true }
        return false
    }

    func lacksTimes(_ engine: Engine) -> Bool {
        if case .answered(timing: .none, _) = tests[engine.id]?.outcome { return true }
        return false
    }

    func endpoint(for id: UUID) async throws -> Endpoint {
        await pending?.value
        return try await registry.endpoint(for: id)
    }

    func learn(_ outcome: EngineTestResult.Outcome, from endpoint: Endpoint) {
        let used = endpoint.engine
        guard let engine = settings.engines.first(where: { $0.id == used.id }), runs[engine.id] == nil,
            engine.model == used.model, engine.parameters == used.parameters,
            keyEndings[engine.accountID] == endpoint.key.map(MaskedKey.ending)
        else { return }
        record(EngineTestResult(host: endpoint.account.host, outcome: outcome), for: engine)
    }

    @discardableResult
    func add(_ engine: Engine, account: Account, key: String?, testing: Bool = true) -> Engine {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.add(engine, account: account)
        selectedID = engine.id
        if let key, !key.isEmpty {
            keyEndings[account.id] = MaskedKey.ending(of: key)
            causeChanged?(.key(account: account.id))
        }
        persist { try await $0.add(engine, account: account, key: key) }
        if testing { test(engine) }
        return engine
    }

    func update(_ engine: Engine) {
        guard let saved = settings.engines.first(where: { $0.id == engine.id }) else { return }
        settings.update(engine)
        let changesAnswer = engine.model != saved.model || engine.parameters != saved.parameters
        if changesAnswer {
            if let result = tests[engine.id], setAside[engine.id] == nil {
                setAside[engine.id] = SetAsideResult(engine: saved, result: result)
            }
            forget(engine.id)
        }
        if changesAnswer || engine.uploadLimit != saved.uploadLimit {
            causeChanged?(.settings(engine: engine.id))
        }
        persist { try await $0.update(engine) }
    }

    func makeDefault(_ engine: Engine) {
        settings.makeDefault(engine)
        persist { try await $0.makeDefault(engine) }
    }

    func remove(_ engine: Engine) {
        let wasSelected = selectedEngine?.id == engine.id
        let index = engines.firstIndex { $0.id == engine.id } ?? 0
        if let orphan = settings.remove(engine) {
            keyEndings.removeValue(forKey: orphan.id)
        }
        if wasSelected {
            selectedID = engines.isEmpty ? nil : engines[min(index, engines.count - 1)].id
        }
        cancelTest(engine)
        persist({ try await $0.remove(engine) }, then: { [weak self] in self?.forget(engine.id) })
    }

    func changeKey(_ key: String, testing engine: Engine) {
        guard changeKey(key, of: engine) else { return }
        test(engine)
    }

    @discardableResult
    func changeKey(_ key: String, of engine: Engine) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let account = account(for: engine) else { return false }
        keyEndings[account.id] = MaskedKey.ending(of: key)
        for user in settings.engines(using: account) {
            forget(user.id)
        }
        persist { registry in
            try await registry.setKey(key, for: account)
            return nil
        }
        causeChanged?(.key(account: account.id))
        return true
    }

    func test(_ engine: Engine) {
        cancelTest(engine)
        let saved = pending
        runs[engine.id] = Task {
            await saved?.value
            let result = await perform(engine)
            guard !Task.isCancelled else { return }
            runs.removeValue(forKey: engine.id)
            guard settings.engines.contains(where: { $0.id == engine.id }) else { return }
            record(result, for: engine)
        }
    }

    private func record(_ result: EngineTestResult, for engine: Engine) {
        tests[engine.id] = result
        if case .failed(.unauthorized, _) = result.outcome {
            for other in sharing(engine) where runs[other.id] == nil {
                tests[other.id] = result
            }
        }
        saveTests()
    }

    func cancelTest(_ engine: Engine) {
        runs.removeValue(forKey: engine.id)?.cancel()
    }

    private func perform(_ engine: Engine) async -> EngineTestResult {
        let host = account(for: engine)?.host ?? ""
        do {
            let endpoint = try await registry.endpoint(for: engine.id)
            try await Self.makeSample(at: sample)
            try Task.checkCancellation()
            return try await tester.test(endpoint, sample: sample)
        } catch {
            if !Task.isCancelled {
                logger.error("Engine test failed locally: \(error)")
            }
            return EngineTestResult(host: host, outcome: .failed(.local, status: nil))
        }
    }

    nonisolated private static func makeSample(at sample: URL) async throws {
        guard !FileManager.default.fileExists(atPath: sample.path) else { return }
        let text = String(localized: "Hello, this is a Bilby test.", bundle: .module)
        try await SpeechSample.write(text, language: Bundle.module.preferredLocalizations.first ?? "en", to: sample)
    }

    private func persist(
        _ operation: @escaping @Sendable (EngineRegistry) async throws -> EngineSettings?,
        then succeeded: (@MainActor () -> Void)? = nil
    ) {
        let previous = pending
        let registry = registry
        pendingCount += 1
        pending = Task {
            await previous?.value
            do {
                _ = try await operation(registry)
                succeeded?()
            } catch {
                report(error)
                needsReload = true
            }
            pendingCount -= 1
            await settle()
        }
    }

    private func settle() async {
        guard pendingCount == 0 else { return }
        if needsReload {
            let saved = try? await registry.settings()
            guard pendingCount == 0 else { return }
            if let saved { settings = saved }
            let endings = await readKeyEndings()
            guard pendingCount == 0 else { return }
            keyEndings = endings
            needsReload = false
            restoreResults()
        }
        setAside.removeAll()
    }

    private func restoreResults() {
        for (id, aside) in setAside where tests[id] == nil && runs[id] == nil {
            guard let engine = settings.engines.first(where: { $0.id == id }),
                engine.model == aside.engine.model, engine.parameters == aside.engine.parameters
            else { continue }
            tests[id] = aside.result
        }
        saveTests()
    }

    func waitForSaves() async {
        await pending?.value
    }

    private func forget(_ id: UUID) {
        tests.removeValue(forKey: id)
        runs.removeValue(forKey: id)?.cancel()
        saveTests()
    }

    private func report(_ error: any Error) {
        logger.error("Engine settings: \(error)")
        failure = String(localized: "Bilby couldn’t save your engines: \(error.localizedDescription)", bundle: .module)
    }

    private func savedTests() -> [UUID: EngineTestResult] {
        guard let data = defaults.data(forKey: Self.testsKey),
            let saved = try? JSONDecoder().decode([UUID: EngineTestResult].self, from: data)
        else { return [:] }
        return saved
    }

    private func saveTests() {
        if let data = try? JSONEncoder().encode(tests) {
            defaults.set(data, forKey: Self.testsKey)
        }
    }
}

private struct SetAsideResult {
    let engine: Engine
    let result: EngineTestResult
}
