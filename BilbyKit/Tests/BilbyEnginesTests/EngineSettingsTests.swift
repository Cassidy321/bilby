import Foundation
import Testing

@testable import BilbyEngines

struct EngineSettingsTests {
    private let mistral = Account(name: "Mistral", baseURL: URL(filePath: "/").appending(path: "mistral"))

    @Test func theFirstEngineBecomesTheDefault() {
        var settings = EngineSettings()
        let mini = Engine(name: "Voxtral mini", accountID: mistral.id, model: "voxtral-mini-transcribe-3")
        let small = Engine(name: "Voxtral small", accountID: mistral.id, model: "voxtral-small-transcribe-3")

        settings.add(mini, account: mistral)
        settings.add(small, account: mistral)

        #expect(settings.defaultEngine == mini)
        #expect(settings.accounts == [mistral])
        #expect(settings.engines(using: mistral).count == 2)
    }

    @Test func anyEngineCanBecomeTheDefault() {
        var settings = EngineSettings()
        let mini = Engine(name: "Voxtral mini", accountID: mistral.id, model: "voxtral-mini-transcribe-3")
        let small = Engine(name: "Voxtral small", accountID: mistral.id, model: "voxtral-small-transcribe-3")
        settings.add(mini, account: mistral)
        settings.add(small, account: mistral)

        settings.makeDefault(small)

        #expect(settings.defaultEngine == small)
    }

    @Test func removingTheDefaultPicksTheNextOne() {
        var settings = EngineSettings()
        let mini = Engine(name: "Voxtral mini", accountID: mistral.id, model: "voxtral-mini-transcribe-3")
        let small = Engine(name: "Voxtral small", accountID: mistral.id, model: "voxtral-small-transcribe-3")
        settings.add(mini, account: mistral)
        settings.add(small, account: mistral)

        let orphan = settings.remove(mini)

        #expect(settings.defaultEngine == small)
        #expect(orphan == nil)
    }

    @Test func removingTheLastEngineOfAnAccountReturnsTheAccount() {
        var settings = EngineSettings()
        let mini = Engine(name: "Voxtral mini", accountID: mistral.id, model: "voxtral-mini-transcribe-3")
        settings.add(mini, account: mistral)

        let orphan = settings.remove(mini)

        #expect(orphan == mistral)
        #expect(settings.accounts.isEmpty)
        #expect(settings.defaultEngine == nil)
    }

    @Test func settingsRoundTripThroughTheStore() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "bilby-\(UUID().uuidString)/engines.json")
        let store = EngineSettingsStore(file: file)
        var settings = EngineSettings()
        settings.add(
            Engine(name: "Groq turbo", accountID: mistral.id, model: "whisper-large-v3-turbo", uploadLimit: 25_000_000),
            account: mistral)

        try await store.save(settings)

        #expect(try await store.load() == settings)
        let json = try String(contentsOf: file, encoding: .utf8)
        #expect(json.contains("\"defaultEngineId\""))
        #expect(!json.lowercased().contains("key\""))
    }

    @Test func noFileMeansNoEngine() async throws {
        let store = EngineSettingsStore(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
        #expect(try await store.load() == EngineSettings())
    }

    @Test func presetsAreBundledAndEditable() throws {
        let presets = try Preset.bundled()
        #expect(presets.map(\.id) == ["mistral", "groq", "local"])

        let mistralPreset = try #require(presets.first)
        let account = mistralPreset.makeAccount()
        let engine = mistralPreset.makeEngine(
            name: "Voxtral small", model: "voxtral-small-transcribe-3", account: account)

        #expect(account.baseURL.absoluteString == "https://api.mistral.ai/v1")
        #expect(engine.model == "voxtral-small-transcribe-3")
        #expect(engine.parameters == [Parameter("timestamp_granularities", "segment"), Parameter("diarize", "true")])
        #expect(presets[1].uploadLimit == 25_000_000)
        #expect(presets[2].needsKey == false)
    }

    @Test func presetsNameTheirModelsAndRecogniseTheirAccounts() throws {
        let presets = try Preset.bundled()
        let groq = try #require(presets.first { $0.id == "groq" })

        #expect(groq.makeEngine(account: groq.makeAccount()).name == "Groq turbo")
        #expect(groq.name(for: "some-new-model") == "some-new-model")
        #expect(Preset.matching(groq.makeAccount(), in: presets)?.id == "groq")
        let lan = Account(
            name: "Serveur maison", baseURL: URL(string: "http://192.168.1.40:8000/v1") ?? URL(filePath: "/"))
        #expect(Preset.matching(lan, in: presets) == nil)
    }

    @Test(arguments: [
        ("https://api.example.com/v1", true),
        ("HTTPS://API.example.com:443/v1/", true),
        ("http://api.example.com/v1", false),
        ("https://api.example.com:8443/v1", false),
        ("https://api.example.com/v2", false),
        ("https://other.example.com/v1", false),
    ])
    func anAccountServesOnlyItsExactAddress(address: String, expected: Bool) throws {
        let account = Account(name: "Example", baseURL: try #require(URL(string: "https://api.example.com/v1")))
        #expect(account.serves(try #require(URL(string: address))) == expected)
    }

    @Test func memoryKeyStoreKeepsOneKeyPerAccount() throws {
        let keys = MemoryKeyStore()
        try keys.setKey("first", for: mistral.id)
        try keys.setKey("second", for: mistral.id)
        #expect(try keys.key(for: mistral.id) == "second")
        try keys.removeKey(for: mistral.id)
        #expect(try keys.key(for: mistral.id) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BILBY_KEYCHAIN_TESTS"] != nil))
    func keychainStoresAndRemovesAKey() throws {
        let keys = KeychainKeyStore(service: "io.github.cassidy321.bilby.tests")
        let account = UUID()
        try keys.setKey("sk-test", for: account)
        #expect(try keys.key(for: account) == "sk-test")
        #expect(try keys.accounts().contains(account))
        try keys.removeKey(for: account)
        #expect(try keys.key(for: account) == nil)
    }
}
