import BilbyCore
import BilbyEngines
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyUI

@MainActor
@Suite(.scratch)
struct EnginesModelTests {
    private let host = "\(UUID().uuidString.lowercased()).test"
    private let folder = Scratch.folder.appending(path: "ui")
    private let keys = MemoryKeyStore()
    private let defaults: UserDefaults

    init() throws {
        defaults = try Scratch.defaults()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fake audio".utf8).write(to: folder.appending(path: "sample.m4a"))
        let answer = #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello","speaker":"speaker_0"}]}"#
        StubProtocol.register(host: host) { _ in (200, [:], Data(answer.utf8)) }
    }

    private var account: Account {
        Account(name: "Mistral", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
    }

    private func makeModel(file: String = "engines.json", keys: (any KeyStore)? = nil) -> EnginesModel {
        let model = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: file)), keys: keys ?? self.keys),
            tester: EngineTester(client: EngineClient(session: StubProtocol.session()), workFolder: folder),
            defaults: defaults,
            sample: folder.appending(path: "sample.m4a"))
        Scratch.beforeCleanup { await model.waitForSaves() }
        return model
    }

    private func settle(_ model: EnginesModel) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while !model.testing.isEmpty, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await model.waitForSaves()
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while !condition(), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    private func leaveTheServerSilent() {
        StubProtocol.register(host: host) { _ in nil }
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

    @Test func aKeyChangedWhileATestRunsIsTestedWithTheNewKey() async throws {
        let gate = DispatchSemaphore(value: 0)
        let answer = #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello"}]}"#
        StubProtocol.register(host: host) { request in
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-old" else {
                return (401, [:], Data(#"{"message":"Unauthorized"}"#.utf8))
            }
            gate.wait()
            return (200, [:], Data(answer.utf8))
        }
        let model = makeModel()
        await model.load()
        let account = account
        let engine = model.add(
            Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-old")
        let deadline = Date.now.addingTimeInterval(10)
        while StubProtocol.requests(for: host).isEmpty, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        model.changeKey("sk-new", testing: engine)
        try await Task.sleep(for: .milliseconds(200))
        gate.signal()
        try await settle(model)

        let sent = StubProtocol.requests(for: host).map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(sent.contains("Bearer sk-new"))
        #expect(model.tests[engine.id]?.outcome == .failed(.unauthorized, status: 401))
    }

    @Test func aCancelledTestStopsItsRequestAndKeepsTheLastResult() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        try await settle(model)
        let last = try #require(model.tests[engine.id])
        let stops = StubProtocol.stops(for: host)
        leaveTheServerSilent()
        model.test(engine)
        try await wait { StubProtocol.requests(for: host).count == 2 }

        model.cancelTest(engine)

        #expect(model.testing.isEmpty)
        #expect(model.tests[engine.id] == last)
        try await wait { StubProtocol.stops(for: host) == stops + 1 }
        #expect(model.tests[engine.id] == last)
    }

    @Test func aFirstTestCancelledBeforeItsRequestSendsNothing() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")

        model.cancelTest(engine)

        #expect(model.status(of: engine) == .untested)
        await model.waitForSaves()
        #expect(try keys.key(for: account.id) == "k")
        model.test(engine)
        try await settle(model)
        #expect(StubProtocol.requests(for: host).count == 1)
    }

    @Test func aTestStartedAfterACancelledOneGetsItsOwnResult() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        leaveTheServerSilent()
        let engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        try await wait { StubProtocol.requests(for: host).count == 1 }
        model.cancelTest(engine)
        StubProtocol.register(host: host) { _ in (503, [:], Data()) }

        model.test(engine)
        try await settle(model)

        #expect(model.tests[engine.id]?.outcome == .failed(.server, status: 503))
    }

    @Test(arguments: OutdatedBy.allCases)
    func anOutdatedTestStopsItsRequest(reason: OutdatedBy) async throws {
        let model = makeModel()
        await model.load()
        let account = account
        leaveTheServerSilent()
        var engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        try await wait { StubProtocol.requests(for: host).count == 1 }

        switch reason {
        case .anotherTest: model.test(engine)
        case .anotherModel:
            engine.model = "another-model"
            model.update(engine)
        case .removal: model.remove(engine)
        }

        try await wait { StubProtocol.stops(for: host) == 1 }
        model.cancelTest(engine)
    }

    @Test func cancellingTheTestOfANewKeyDoesNotShowTheResultOfTheOldOne() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        try await settle(model)
        leaveTheServerSilent()

        model.changeKey("another-key", testing: engine)
        model.cancelTest(engine)

        #expect(model.status(of: engine) == .untested)
    }

    @Test func voiceOverHearsACancelledTestAsCancelled() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        var before = model.testActivity
        try await settle(model)
        #expect(model.announcements(since: before) == ["Mini, \(localized("Ready"))"])

        before = model.testActivity
        model.test(engine)
        #expect(model.announcements(since: before) == [localized("Testing \("Mini")")])

        before = model.testActivity
        model.cancelTest(engine)
        #expect(model.announcements(since: before) == [localized("Test of \("Mini") cancelled")])
    }

    @Test func aKeyThatCouldNotBeSavedIsNotShown() async throws {
        let flaky = FlakyKeyStore()
        let model = makeModel(keys: flaky)
        await model.load()
        let account = account
        let engine = model.add(
            Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-old-AAAA")
        try await settle(model)

        flaky.failWrites()
        model.changeKey("sk-new-BBBB", testing: engine)
        try await settle(model)

        #expect(model.failure != nil)
        #expect(try flaky.key(for: account.id) == "sk-old-AAAA")
        #expect(model.keyEndings[account.id] == "AAAA")
    }

    @Test func aRemovalThatCouldNotBeSavedKeepsTheKeyAndTheResult() async throws {
        let model = makeModel(file: "locked/engines.json")
        await model.load()
        let account = account
        let engine = model.add(
            Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-AAAA")
        try await settle(model)
        let locked = folder.appending(path: "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        model.remove(engine)
        try await settle(model)

        #expect(model.failure != nil)
        #expect(model.settings.engines == [engine])
        #expect(model.keyEndings[account.id] == "AAAA")
        #expect(model.removalDeletesKey(engine))
        #expect(model.tests[engine.id] != nil)
    }

    @Test func anEditMadeWhileAnotherSaveFailsIsShownAsSaved() async throws {
        let flaky = FlakyKeyStore()
        let model = makeModel(keys: flaky)
        await model.load()
        let account = account
        var engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "sk-1")
        try await settle(model)

        flaky.failWrites()
        model.changeKey("sk-2", testing: engine)
        engine.name = "Renamed"
        model.update(engine)
        try await settle(model)

        let reopened = makeModel(keys: flaky)
        await reopened.load()
        #expect(reopened.settings.engines.map(\.name) == ["Renamed"])
        #expect(model.settings == reopened.settings)
    }

    @Test func aModelThatCouldNotBeSavedKeepsTheResultOfTheOldOne() async throws {
        let model = makeModel(file: "locked/engines.json")
        await model.load()
        let account = account
        var engine = model.add(
            Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-AAAA")
        try await settle(model)
        let locked = folder.appending(path: "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        engine.model = "other"
        model.update(engine)
        #expect(model.tests[engine.id] == nil)
        try await settle(model)

        #expect(model.settings.engines.map(\.model) == ["mini"])
        #expect(model.tests[engine.id] != nil)
    }

    @Test func aRefusedKeyIsShownOnEveryEngineSharingIt() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let mini = model.add(Engine(name: "Mini", accountID: account.id, model: "mini"), account: account, key: "sk-1")
        let small = model.add(Engine(name: "Small", accountID: account.id, model: "small"), account: account, key: nil)
        try await settle(model)
        #expect(model.tests[small.id]?.outcome == .answered(timing: .segment, speakers: true))

        StubProtocol.register(host: host) { _ in (401, [:], Data(#"{"message":"Unauthorized"}"#.utf8)) }
        model.test(mini)
        try await settle(model)

        #expect(model.tests[small.id]?.outcome == .failed(.unauthorized, status: 401))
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

    @Test(arguments: [nil, "not json"])
    func launchingWithoutReadableSettingsKeepsTheKeys(content: String?) async throws {
        let account = account
        try keys.setKey("sk-1", for: account.id)
        let name = "lost-\(UUID().uuidString).json"
        if let content {
            try Data(content.utf8).write(to: folder.appending(path: name))
        }
        let model = makeModel(file: name)

        await model.load()

        #expect(model.isLoaded)
        #expect(try keys.key(for: account.id) == "sk-1")
    }

    @Test func aResultIsForgottenWhenTheModelOrTheParametersChange() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        var engine = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        try await settle(model)

        engine.name = "Renamed"
        model.update(engine)
        #expect(model.tests[engine.id] != nil)

        engine.model = "another-model"
        model.update(engine)
        #expect(model.tests[engine.id] == nil)

        model.test(engine)
        engine.parameters = [Parameter("diarize", "true")]
        model.update(engine)
        #expect(!model.testing.contains(engine.id))
        try await settle(model)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.tests[engine.id] == nil)
    }

    @Test func theSelectionFollowsAddedAndRemovedEngines() async throws {
        let model = makeModel()
        await model.load()
        #expect(model.selectedEngine == nil)
        let mistral = account
        let groq = Account(name: "Groq", baseURL: URL(string: "https://\(host)/groq") ?? URL(filePath: "/"))
        let mini = model.add(Engine(name: "Mini", accountID: mistral.id, model: "m"), account: mistral, key: "k")
        let turbo = model.add(Engine(name: "Turbo", accountID: groq.id, model: "t"), account: groq, key: "k")
        let small = model.add(Engine(name: "Small", accountID: mistral.id, model: "s"), account: mistral, key: nil)
        #expect(model.selectedEngine == small)
        #expect(model.engines == [mini, small, turbo])

        model.remove(turbo)
        #expect(model.selectedEngine == small)
        model.remove(small)
        #expect(model.selectedEngine == mini)
        model.remove(mini)
        #expect(model.selectedEngine == nil)
        try await settle(model)
    }

    @Test func theShortcutTestsTheEngineOnScreen() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let mini = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        let small = model.add(Engine(name: "Small", accountID: account.id, model: "s"), account: account, key: nil)
        try await settle(model)
        let navigation = AppNavigation()

        #expect(model.engineToTest(in: navigation) == mini)
        navigation.openSettings(.engines)
        #expect(model.engineToTest(in: navigation) == small)
        navigation.openSettings(.general)
        #expect(model.engineToTest(in: navigation) == mini)
        navigation.open(.changeKey(mini.id))
        #expect(model.engineToTest(in: navigation) == nil)
    }

    @Test func removingTheDefaultOrTheLastKeyAsksFirst() async throws {
        let model = makeModel()
        await model.load()
        let account = account
        let mini = model.add(Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k")
        #expect(model.consequences(ofRemoving: mini).count == 2)
        let small = model.add(Engine(name: "Small", accountID: account.id, model: "s"), account: account, key: nil)
        #expect(model.needsConfirmation(toRemove: mini))
        #expect(model.consequences(ofRemoving: mini).count == 1)
        #expect(model.consequences(ofRemoving: mini).first?.contains("Small") == true)
        #expect(!model.needsConfirmation(toRemove: small))
        try await settle(model)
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

enum OutdatedBy: CaseIterable {
    case anotherTest
    case anotherModel
    case removal
}

private struct LockedKeyStore: KeyStore {
    func key(for account: UUID) throws -> String? { throw Locked() }
    func setKey(_ key: String, for account: UUID) throws { throw Locked() }
    func removeKey(for account: UUID) throws { throw Locked() }
    func accounts() throws -> [UUID] { throw Locked() }
}

private struct Locked: Error {}

private final class FlakyKeyStore: KeyStore {
    private let memory = MemoryKeyStore()
    private let failing = OSAllocatedUnfairLock(initialState: false)

    func failWrites() { failing.withLock { $0 = true } }

    func key(for account: UUID) throws -> String? { try memory.key(for: account) }

    func setKey(_ key: String, for account: UUID) throws {
        if failing.withLock({ $0 }) { throw Locked() }
        try memory.setKey(key, for: account)
    }

    func removeKey(for account: UUID) throws { try memory.removeKey(for: account) }

    func accounts() throws -> [UUID] { try memory.accounts() }
}
