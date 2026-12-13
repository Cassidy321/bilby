import BilbyCore
import BilbyEngines
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyUI

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MeetingsModelTests {
    nonisolated private static let answer =
        #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello","speaker":"speaker_0"}]}"#

    private let folder = FileManager.default.temporaryDirectory.appending(path: "bilby-meetings-\(UUID().uuidString)")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let said = OSAllocatedUnfairLock(initialState: [String]())

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder),
            defaults: UserDefaults(suiteName: "bilby-meetings-\(UUID().uuidString)") ?? .standard)
        model = Self.makeModel(engines: engines, store: store, client: client, folder: folder, said: said)
    }

    private static func makeModel(
        engines: EnginesModel, store: MeetingStore, client: EngineClient, folder: URL,
        said: OSAllocatedUnfairLock<[String]>
    ) -> MeetingsModel {
        MeetingsModel(
            engines: engines,
            transcriber: Transcriber(store: store, client: client, workFolder: folder.appending(path: "upload"))
        ) { text, priority in said.withLock { $0.append(priority == .high ? "HIGH \(text)" : text) } }
    }

    private enum Server {
        case answers
        case silent
        case status(Int, String)
    }

    @discardableResult
    private func addEngine(_ name: String, _ server: Server = .answers, account: Account? = nil) -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account =
            account ?? Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        set(account.host, to: server)
        let engine = Engine(name: name, accountID: account.id, model: "voxtral")
        return engines.add(engine, account: account, key: "key-\(name)", testing: false)
    }

    private func set(_ host: String, to server: Server) {
        StubProtocol.register(host: host) { _ in
            switch server {
            case .answers: (200, [:], Data(Self.answer.utf8))
            case .silent: nil
            case .status(let status, let body): (status, ["Retry-After": "90"], Data(body.utf8))
            }
        }
    }

    private func host(of engine: Engine) -> String { engines.account(for: engine)?.host ?? "" }

    private func audio(_ name: String, seconds: Double = 1) throws -> URL {
        let url = TestAudio.temporaryURL(name)
        try TestAudio.tonesWithSilence(at: url, parts: [(seconds, true)])
        return url
    }

    private func wait(
        sourceLocation: SourceLocation = #_sourceLocation, for condition: () async throws -> Bool
    ) async throws {
        let deadline = Date.now.addingTimeInterval(20)
        while Date.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("The expected state never came", sourceLocation: sourceLocation)
    }

    private func isUploading(_ id: UUID) -> Bool {
        if case .uploading = model.jobs[id]?.step { true } else { false }
    }

    private func isQueued(_ id: UUID) -> Bool { model.jobs[id]?.step == .queued }

    private func hasAudio(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: store.audioURL(for: id).path)
    }

    @Test func aDroppedFileShowsUpAtOnceThenIsTranscribed() async throws {
        let engine = addEngine("Mini")
        await model.load()

        let ids = model.importFiles([try audio("entretien-lina.wav", seconds: 2)])

        #expect(model.meetings.map(\.title) == ["Entretien lina"])
        #expect(model.selectedID == ids.first)
        #expect(model.jobs[ids[0]]?.isImporting == true)
        try await wait { model.jobs.isEmpty }
        let meeting = try #require(model.selected)
        #expect(meeting.transcription.state == .done)
        #expect(meeting.transcription.result?.engine.name == "Mini")
        #expect(abs(meeting.duration - 2) < 0.1)
        #expect(try await store.meetings() == [meeting])
        #expect(engines.status(of: engine).summary == localized("Ready"))
        #expect(model.card(for: meeting, now: .now) == nil)
    }

    @Test func announcesEachStepOnce() async throws {
        addEngine("Mini")
        await model.load()

        model.importFiles([try audio("point.wav", seconds: 3)])
        try await wait { model.jobs.isEmpty }

        #expect(
            said.withLock { $0 } == [
                localized("Importing \("Point")"), localized("\("Point"): uploading to \("Mini")"),
                localized("\("Point"): transcript ready"),
            ])
    }

    @Test func theEngineIsTheOneChosenWhenTheFileWasDropped() async throws {
        let first = addEngine("First")
        let second = addEngine("Second")
        await model.load()

        model.importFiles([try audio("point.wav", seconds: 2)])
        engines.makeDefault(second)
        try await wait { model.jobs.isEmpty }

        #expect(StubProtocol.requests(for: host(of: first)).count == 1)
        #expect(StubProtocol.requests(for: host(of: second)).isEmpty)
    }

    @Test func importsNeverWaitForTranscriptionsWhichGoTwoAtATime() async throws {
        let engine = addEngine("Slow", .silent)
        await model.load()

        let ids = model.importFiles(try ["a.wav", "b.wav", "c.wav", "d.wav"].map { try audio($0) })
        try await wait { ids.filter(isUploading).count == 2 && ids.filter(isQueued).count == 2 }

        #expect(ids.allSatisfy(hasAudio))
        try await wait { StubProtocol.requests(for: host(of: engine)).count == 2 }
        let late = model.importFiles([try audio("late.wav")])[0]
        try await wait { isQueued(late) }
        #expect(hasAudio(late))

        let next = try #require(ids.first(where: isQueued))
        model.cancel(try #require(ids.first(where: isUploading)))
        #expect(model.jobs[next]?.step == .preparing(0))
        #expect(isQueued(late))
        try await wait { isUploading(next) }
    }

    @Test func cancellingAnImportRemovesTheMeetingAndKeepsTheOriginal() async throws {
        addEngine("Mini")
        await model.load()
        let file = try audio("long.wav", seconds: 600)

        let id = model.importFiles([file])[0]
        try await wait { model.meeting(id)?.duration ?? 0 > 0 }
        #expect(model.jobs[id]?.isImporting == true)
        model.cancel(id)

        #expect(model.meetings.isEmpty)
        #expect(model.jobs.isEmpty)
        try await wait { !FileManager.default.fileExists(atPath: store.folder(for: id).path) }
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(model.refusedImports.isEmpty)
    }

    @Test func cancellingAtAnyLaterStepKeepsTheAudio() async throws {
        addEngine("Slow", .silent)
        await model.load()
        let ids = model.importFiles([
            try audio("a.wav"), try audio("b.wav", seconds: 300), try audio("c.wav", seconds: 300),
        ])
        try await wait { isUploading(ids[0]) && ids.allSatisfy { model.jobs[$0]?.isImporting == false } }
        let preparing = try #require(ids.dropFirst().first { model.jobs[$0]?.step != .queued })
        let queued = try #require(ids.first { model.jobs[$0]?.step == .queued })

        for id in [queued, preparing, ids[0]] {
            model.cancel(id)
            #expect(model.meeting(id)?.transcription.state == TranscriptionStatus.State.none)
            #expect(model.jobs[id] == nil)
        }

        #expect(model.meetings.count == 3)
        try await wait {
            try await store.meetings().allSatisfy { $0.transcription.state == TranscriptionStatus.State.none }
        }
        #expect(ids.allSatisfy(hasAudio))
    }

    @Test func aCancelledMeetingCanBeTranscribedAgainRightAway() async throws {
        let engine = addEngine("Mini", .silent)
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { isUploading(id) }

        model.cancel(id)
        set(host(of: engine), to: .answers)
        model.transcribe([id], with: engine)

        #expect(model.jobs[id]?.step == .preparing(0))
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.transcription.state == .done)
        #expect(try await store.meetings().first?.transcription.state == .done)
    }

    @Test func removingAnEngineStopsItsTranscriptionsAndKeepsTheAudio() async throws {
        let busy = addEngine("Busy", .silent)
        let busyHost = host(of: busy)
        let other = addEngine("Other")
        await model.load()
        let ids = model.importFiles([try audio("a.wav"), try audio("b.wav"), try audio("c.wav")])
        try await wait {
            StubProtocol.requests(for: busyHost).count == 2 && ids.filter(isQueued).count == 1
        }
        #expect(model.needsConfirmation(toRemove: busy))
        #expect(
            model.consequences(ofRemoving: busy).first
                == localized("\(3) transcriptions in progress will stop. The audio is kept."))

        model.remove(busy)

        #expect(model.jobs.isEmpty)
        #expect(model.meetings.allSatisfy { $0.transcription.state == TranscriptionStatus.State.none })
        #expect(ids.allSatisfy(hasAudio))
        #expect(engines.defaultEngine?.id == other.id)
        try await wait { StubProtocol.stops(for: busyHost) == 2 }
        #expect(StubProtocol.requests(for: host(of: other)).isEmpty)
    }

    @Test func anImportWhoseEngineIsRemovedIsNotSentElsewhere() async throws {
        let removed = addEngine("Removed")
        let other = addEngine("Other")
        await model.load()
        let id = model.importFiles([try audio("a.wav", seconds: 60)])[0]

        model.remove(removed)
        try await wait { model.jobs.isEmpty }

        #expect(hasAudio(id))
        #expect(model.meeting(id)?.transcription.state == TranscriptionStatus.State.none)
        #expect(StubProtocol.requests(for: host(of: other)).isEmpty)
    }

    @Test func withoutEngineTheMeetingWaitsForTheOneThatIsAdded() async throws {
        await engines.load()
        await model.load()
        let navigation = AppNavigation()
        model.importFiles([try audio("a.wav", seconds: 60), try audio("b.wav")], navigation: navigation)
        #expect(navigation.dialog == .addEngine)
        #expect(navigation.settings == nil)
        #expect(Set(navigation.meetingsAwaitingEngine) == Set(model.meetings.map(\.id)))
        try await wait { model.jobs.count == 1 }
        let actions = model.meetings.map { model.card(for: $0, now: .now)?.action }
        #expect(actions.contains(.addEngine))

        model.transcribe(navigation.meetingsAwaitingEngine, with: addEngine("New"))
        try await wait { model.jobs.isEmpty }

        #expect(model.meetings.allSatisfy { $0.transcription.state == .done })
    }

    @Test func aRefusedKeyIsToldEverywhereButItsMessageIsNotKept() async throws {
        let engine = addEngine("Mini", .status(401, #"{"message":"Invalid API Key"}"#))
        let account = try #require(engines.account(for: engine))
        let twin = engines.add(
            Engine(name: "Small", accountID: account.id, model: "small"), account: account, key: nil, testing: false)
        await model.load()

        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        let meeting = try #require(model.meeting(id))
        #expect(meeting.transcription.httpStatus == 401)
        let card = try #require(model.card(for: meeting, now: .now))
        #expect(card.title == localized("\(localized("Key refused by \(account.host)")) (error \("401"))"))
        #expect(card.note.hasPrefix(localized("The audio is kept. \("")")))
        #expect(card.action == .retry)
        #expect(model.rowStatus(of: meeting) == .failure(localized("Key refused")))
        #expect(engines.status(of: twin).badge == .failure)
        #expect(said.withLock { $0.last } == "HIGH A, \(card.title)")
        #expect(try await store.meetings() == [meeting])
        let file = try String(contentsOf: store.url(of: MeetingStore.meetingFile, for: id), encoding: .utf8)
        #expect(!file.contains("Invalid API Key"))
    }

    @Test func tryingAgainUsesTheEngineOfTheMoment() async throws {
        let broken = addEngine("Broken", .status(504, ""))
        let working = addEngine("Working")
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        engines.makeDefault(working)
        let card = try #require(model.selected.flatMap { model.card(for: $0, now: .now) })
        #expect(card.title == localized("\(localized("\(host(of: broken)) has a problem")) (error \("504"))"))
        #expect(card.note.contains(localized("\(host(of: working)) over HTTPS")))
        model.perform(.retry, on: id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        #expect(model.selected?.transcription.result?.engine.name == "Working")
    }

    @Test func aRateLimitSaysUntilWhenToWait() async throws {
        addEngine("Groq", .status(429, ""))
        await model.load()
        model.importFiles([try audio("a.wav")])
        try await wait { model.jobs.isEmpty }

        let note = try #require(model.selected.flatMap { model.card(for: $0, now: .now) }).note
        #expect(
            note.contains(localized("\("Service") asks to wait until \(Wording.time(.now.addingTimeInterval(90))).")))
    }

    @Test func aFileWithoutSoundOrUnreadableIsNotImported() async throws {
        addEngine("Mini")
        await model.load()
        let broken = TestAudio.temporaryURL("broken.m4a")
        try Data("not audio".utf8).write(to: broken)
        let good = try audio("good.wav")

        model.importFiles([broken, good, TestAudio.temporaryURL("notes.pdf")])
        #expect(model.meetings.count == 2)
        try await wait { model.jobs.isEmpty }

        #expect(model.meetings.map(\.title) == ["Good"])
        #expect(model.refusedImports == [RefusedImport(fileName: "broken.m4a", failure: .unreadable)])
        #expect(try await store.meetings().count == 1)
        #expect(RefusalText(model.refusedImports).title == localized("Bilby can’t read “\("broken.m4a")”"))
    }

    @Test func launchRestoresWhatAQuitInterrupted() async throws {
        let interrupted = Meeting(title: "Running", createdAt: .now, origin: .imported("r.m4a"), duration: 60)
        let waiting = Meeting(title: "Waiting", createdAt: .now, origin: .imported("w.m4a"), duration: 60)
        let half = Meeting(title: "Half imported", createdAt: .now, origin: .imported("h.m4a"))
        for meeting in [interrupted, waiting, half] { try await store.create(meeting) }
        try await store.update(interrupted.id) { $0.transcription = TranscriptionStatus(state: .running) }
        try await store.update(waiting.id) { $0.transcription = TranscriptionStatus(state: .queued) }

        await model.load()

        #expect(model.meetings.map(\.title) == ["Running", "Waiting"])
        #expect(model.meetings.allSatisfy { $0.transcription.state == TranscriptionStatus.State.none })
        #expect(model.jobs.isEmpty)
        #expect(model.selectedID == interrupted.id)
    }

    @Test func aFileDroppedWhileTheListLoadsIsNotTakenForALeftover() async throws {
        addEngine("Mini")
        for index in 0..<50 {
            try await store.create(
                Meeting(title: "Old \(index)", createdAt: .distantPast, origin: .imported("o.m4a"), duration: 60))
        }
        let file = try audio("new.wav")

        async let loaded: Void = model.load()
        await Task.yield()
        model.importFiles([file])
        await loaded
        try await wait { model.jobs.isEmpty }

        #expect(model.meetings.count == 51)
        #expect(model.meetings.first?.title == "New")
        #expect(model.meetings.first?.transcription.state == .done)
    }

    @Test func reopeningTheWindowDoesNotLoadAgain() async throws {
        addEngine("Slow", .silent)
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { isUploading(id) }

        await model.load()

        #expect(isUploading(id))
        #expect(model.meetings.count == 1)
        #expect(try await store.meetings().first?.transcription.state == .running)
    }

    @Test func cancellingARetryThatHadNotStartedForgetsTheFailureForGood() async throws {
        let engine = addEngine("Slow", .silent)
        var failed = Meeting(title: "Failed", createdAt: .distantPast, origin: .imported("f.m4a"), duration: 60)
        failed.transcription = TranscriptionStatus(state: .failed, error: .server, httpStatus: 504, engineID: engine.id)
        try await store.create(failed)
        await model.load()

        model.transcribe([failed.id], with: engine)
        #expect(model.jobs[failed.id] != nil)
        model.cancel(failed.id)
        #expect(model.meeting(failed.id)?.transcription.state == TranscriptionStatus.State.none)

        try await wait {
            try await store.meetings().first { $0.id == failed.id }?.transcription.state
                == TranscriptionStatus.State.none
        }
    }
}
