import BilbyCore
import BilbyEngines
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyUI

@MainActor
struct EnginesModelTests {
    private let host = "\(UUID().uuidString.lowercased()).test"
    private let folder = FileManager.default.temporaryDirectory.appending(path: "bilby-ui-\(UUID().uuidString)")
    private let keys = MemoryKeyStore()
    private let defaults = UserDefaults(suiteName: "bilby-ui-\(UUID().uuidString)") ?? .standard

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fake audio".utf8).write(to: folder.appending(path: "sample.m4a"))
        let answer = #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello","speaker":"speaker_0"}]}"#
        StubProtocol.register(host: host) { _ in (200, [:], Data(answer.utf8)) }
    }

    private var account: Account {
        Account(name: "Mistral", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
    }

    private func makeModel(file: String = "engines.json") -> EnginesModel {
        EnginesModel(
            registry: EngineRegistry(store: EngineSettingsStore(file: folder.appending(path: file)), keys: keys),
            tester: EngineTester(client: EngineClient(session: StubProtocol.session()), workFolder: folder),
            defaults: defaults,
            sample: folder.appending(path: "sample.m4a"))
    }

    private func settle(_ model: EnginesModel) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while !model.testing.isEmpty, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await model.waitForSaves()
    }

    @Test func anAddedEngineBecomesTheDefaultAndIsTestedAndRemembered() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let engine = model.add(
            Engine(name: "Voxtral mini", accountID: account.id, model: "voxtral-mini-transcribe-3"),
            account: account, key: " sk-abcd7Q2d\n")

        #expect(model.defaultEngine == engine)
        #expect(model.keyEndings[account.id] == "7Q2d")
        #expect(model.testing.contains(engine.id))
        try await settle(model)
        #expect(model.tests[engine.id]?.outcome == .answered(timing: .segment, speakers: true))
        #expect(try keys.key(for: account.id) == "sk-abcd7Q2d")

        let reopened = makeModel()
        await reopened.load()
        #expect(reopened.settings.engines == [engine])
        #expect(reopened.keyEndings[account.id] == "7Q2d")
        #expect(reopened.tests[engine.id]?.outcome == .answered(timing: .segment, speakers: true))
    }

    @Test func quickEditsAreSavedInOrder() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        var engine = model.add(Engine(name: "V", accountID: account.id, model: "m"), account: account, key: "k")
        for name in ["Vo", "Vox", "Voxt", "Voxtral", "Voxtral mini"] {
            engine.name = name
            model.update(engine)
        }
        try await settle(model)

        let reopened = makeModel()
        await reopened.load()
        #expect(reopened.settings.engines.map(\.name) == ["Voxtral mini"])
    }

    @Test func onlyTheLastEngineOfAnAccountTakesItsKeyAway() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let mini = model.add(Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-1")
        let small = model.add(Engine(name: "Small", accountID: account.id, model: "small"), account: account, key: nil)
        try await settle(model)

        #expect(!model.removalDeletesKey(mini))
        model.remove(mini)
        #expect(model.defaultEngine == small)
        #expect(model.removalDeletesKey(small))
        model.remove(small)
        try await settle(model)

        #expect(model.keyEndings.isEmpty)
        #expect(model.tests.isEmpty)
        #expect(try keys.key(for: account.id) == nil)
    }

    @Test func aNewKeyForgetsTheResultsOfEnginesSharingIt() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let mini = model.add(Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-1")
        let small = model.add(Engine(name: "Small", accountID: account.id, model: "small"), account: account, key: nil)
        try await settle(model)
        #expect(model.tests[small.id] != nil)

        model.changeKey("sk-new-key-x81K", testing: mini)
        #expect(model.tests[small.id] == nil)
        try await settle(model)

        #expect(model.keyEndings[account.id] == "x81K")
        #expect(try keys.key(for: account.id) == "sk-new-key-x81K")
        #expect(model.tests[mini.id] != nil)
    }

    @Test func anUnreadableKeyDoesNotStopTheEnginesFromLoading() async throws {
        let account = account
        let engine = Engine(name: "Mini", accountID: account.id, model: "mini")
        let file = folder.appending(path: "locked.json")
        let writer = EngineRegistry(store: EngineSettingsStore(file: file), keys: keys)
        try await writer.add(engine, account: account, key: "sk-1")
        let model = EnginesModel(
            registry: EngineRegistry(store: EngineSettingsStore(file: file), keys: LockedKeyStore()),
            defaults: defaults, sample: folder.appending(path: "sample.m4a"))

        await model.load()

        #expect(model.isLoaded)
        #expect(model.settings.engines == [engine])
        #expect(model.failure == nil)
        #expect(model.keyEndings.isEmpty)
    }

    @Test func settingsFromANewerBilbyAreShownButNotChanged() async throws {
        let file = folder.appending(path: "newer.json")
        let account = account
        let engine = Engine(name: "Mini", accountID: account.id, model: "mini")
        let accountJSON = #"{"id":"\#(account.id)","name":"Mistral","baseURL":"\#(account.baseURL)"}"#
        let engineJSON =
            #"{"id":"\#(engine.id)","name":"Mini","accountId":"\#(account.id)","model":"mini","parameters":[]}"#
        let json = #"{"formatVersion":2,"accounts":[\#(accountJSON)],"engines":[\#(engineJSON)]}"#
        try Data(json.utf8).write(to: file)
        let model = makeModel(file: "newer.json")
        await model.load()
        #expect(model.settings.isReadOnly)

        var renamed = engine
        renamed.name = "Renamed"
        model.update(renamed)
        try await settle(model)

        #expect(model.failure != nil)
        #expect(model.settings.engines.map(\.name) == ["Mini"])
    }
}

private struct LockedKeyStore: KeyStore {
    func key(for account: UUID) throws -> String? { throw Locked() }
    func setKey(_ key: String, for account: UUID) throws { throw Locked() }
    func removeKey(for account: UUID) throws { throw Locked() }
    func accounts() throws -> [UUID] { throw Locked() }
}

private struct Locked: Error {}
