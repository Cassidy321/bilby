import BilbyCore
import Foundation
import Testing

@testable import BilbyEngines

struct EngineRegistryTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "bilby-engines-\(UUID().uuidString)")
    private let keys = MemoryKeyStore()
    private let mistral = Account(name: "Mistral", baseURL: URL(filePath: "/mistral"))
    private let groq = Account(name: "Groq", baseURL: URL(filePath: "/groq"))

    private var file: URL { folder.appending(path: "engines.json") }
    private var registry: EngineRegistry { EngineRegistry(store: EngineSettingsStore(file: file), keys: keys) }

    private func engine(_ name: String, _ account: Account) -> Engine {
        Engine(name: name, accountID: account.id, model: name.lowercased())
    }

    @Test func writingAlwaysStampsTheCurrentVersion() throws {
        let older = #"{"formatVersion":0,"accounts":[],"engines":[]}"#
        let settings = try BilbyJSON.decoder().decode(EngineSettings.self, from: Data(older.utf8))
        let written = try JSONSerialization.jsonObject(with: BilbyJSON.encoder().encode(settings)) as? [String: Any]
        #expect(written?["formatVersion"] as? Int == EngineSettings.currentFormatVersion)
    }

    @Test func settingsFromANewerBilbyAreNeverOverwritten() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"formatVersion":2,"accounts":[],"engines":[],"somethingNew":true}"#.utf8).write(to: file)
        let store = EngineSettingsStore(file: file)

        let settings = try await store.load()

        #expect(settings.isReadOnly)
        await #expect(throws: EngineSettingsError.newerFormat) { try await store.save(settings) }
        #expect(try String(contentsOf: file, encoding: .utf8).contains("somethingNew"))
    }

    @Test func anUnreadableFileIsSetAsideNotOverwritten() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)

        let settings = try await registry.settings()

        #expect(settings == EngineSettings())
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let aside = try #require(names.first { $0.hasPrefix("engines.corrupt-") })
        #expect(try Data(contentsOf: folder.appending(path: aside)) == Data("not json".utf8))
    }

    @Test func addingAnEngineStoresItsKey() async throws {
        let settings = try await registry.add(engine("Voxtral mini", mistral), account: mistral, key: "sk-mistral")

        #expect(settings.engines.count == 1)
        #expect(try keys.key(for: mistral.id) == "sk-mistral")
        #expect(try await registry.settings() == settings)
    }

    @Test func removingTheLastEngineOfAnAccountDeletesItsKey() async throws {
        let mini = engine("Voxtral mini", mistral)
        let small = engine("Voxtral small", mistral)
        try await registry.add(mini, account: mistral, key: "sk-mistral")
        try await registry.add(small, account: mistral, key: nil)

        try await registry.remove(mini)
        #expect(try keys.key(for: mistral.id) == "sk-mistral")

        try await registry.remove(small)
        #expect(try keys.key(for: mistral.id) == nil)
        #expect(try await registry.settings().accounts.isEmpty)
    }

    @Test func orphanKeysArePrunedAndKnownKeysKept() async throws {
        try await registry.add(engine("Groq turbo", groq), account: groq, key: "sk-groq")
        let forgotten = UUID()
        try keys.setKey("sk-left-behind", for: forgotten)

        let pruned = try await registry.pruneOrphanKeys()

        #expect(pruned == [forgotten])
        #expect(try keys.key(for: forgotten) == nil)
        #expect(try keys.key(for: groq.id) == "sk-groq")
    }

    @Test func missingSettingsNeverPruneKeys() async throws {
        try keys.setKey("sk-mistral", for: mistral.id)

        let pruned = try await registry.pruneOrphanKeys()

        #expect(pruned.isEmpty)
        #expect(try keys.key(for: mistral.id) == "sk-mistral")
    }

    @Test func unreadableSettingsNeverPruneKeys() async throws {
        try await registry.add(engine("Voxtral mini", mistral), account: mistral, key: "sk-mistral")
        try Data("not json".utf8).write(to: file)

        _ = try await registry.settings()
        try await registry.pruneOrphanKeys()

        #expect(try keys.key(for: mistral.id) == "sk-mistral")
    }

    @Test func settingsFromANewerBilbyNeverPruneKeys() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"formatVersion":2,"accounts":[],"engines":[]}"#.utf8).write(to: file)
        try keys.setKey("sk-mistral", for: mistral.id)

        try await registry.pruneOrphanKeys()

        #expect(try keys.key(for: mistral.id) == "sk-mistral")
    }

    @Test func aKeyAddedDuringPruningIsKept() async throws {
        try await registry.add(engine("Groq turbo", groq), account: groq, key: "sk-groq")
        var settings = try await registry.settings()
        settings.add(engine("Voxtral mini", mistral), account: mistral)
        let added = try BilbyJSON.encoder().encode(settings)
        let store = AddingKeyStore(memory: keys, account: mistral.id) { [file] in try added.write(to: file) }

        try await EngineRegistry(store: EngineSettingsStore(file: file), keys: store).pruneOrphanKeys()

        #expect(try keys.key(for: mistral.id) == "sk-mistral")
        #expect(try keys.key(for: groq.id) == "sk-groq")
    }

    @Test func anEditedEngineIsSavedInPlace() async throws {
        let mini = engine("Mini", mistral)
        try await registry.add(mini, account: mistral, key: "k")
        try await registry.add(engine("Small", mistral), account: mistral, key: nil)

        var renamed = mini
        renamed.name = "Voxtral mini"
        renamed.parameters = [Parameter("diarize", "true")]
        let settings = try await registry.update(renamed)

        #expect(settings.engines.map(\.name) == ["Voxtral mini", "Small"])
        #expect(try await registry.settings().engines.first == renamed)
        #expect(settings.defaultEngineID == mini.id)
    }

    @Test func anyEngineCanBecomeTheDefault() async throws {
        let mini = engine("Voxtral mini", mistral)
        let turbo = engine("Groq turbo", groq)
        try await registry.add(mini, account: mistral, key: nil)
        try await registry.add(turbo, account: groq, key: nil)

        let settings = try await registry.makeDefault(turbo)

        #expect(settings.defaultEngine == turbo)
        #expect(try await registry.settings().defaultEngine == turbo)
    }
}

private struct AddingKeyStore: KeyStore {
    let memory: MemoryKeyStore
    let account: UUID
    let saveSettings: @Sendable () throws -> Void

    func key(for account: UUID) throws -> String? { try memory.key(for: account) }
    func setKey(_ key: String, for account: UUID) throws { try memory.setKey(key, for: account) }
    func removeKey(for account: UUID) throws { try memory.removeKey(for: account) }

    func accounts() throws -> [UUID] {
        try saveSettings()
        try memory.setKey("sk-mistral", for: account)
        return try memory.accounts()
    }
}
