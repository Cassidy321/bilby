import AppKit
import BilbyCore
import BilbyEngines
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyUI

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct MeetingsModelTests {
    nonisolated private static let answer =
        #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello","speaker":"speaker_0"}]}"#

    private let folder = Scratch.folder.appending(path: "meetings")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let said = OSAllocatedUnfairLock(initialState: [String]())
    private let center = FakeNoticeCenter()
    private let frontmost = Frontmost()
    private let conversions = Conversions()

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder),
            defaults: try Scratch.defaults())
        model = try Self.makeModel(
            engines: engines, store: store, client: client, folder: folder, said: said,
            convert: conversions.convert, notices: try .fake(center, frontmost: frontmost))
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private static func makeModel(
        engines: EnginesModel, store: MeetingStore, client: EngineClient, folder: URL,
        said: OSAllocatedUnfairLock<[String]>, convert: @escaping AudioConversion, notices: Notices
    ) throws -> MeetingsModel {
        MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: client, workFolder: folder.appending(path: "upload"), convert: convert),
            notices: notices, defaults: try Scratch.defaults()
        ) { text, priority in said.withLock { $0.append(priority == .high ? "HIGH \(text)" : text) } }
    }

    private enum Server {
        case answers
        case silent
        case status(Int, String)
        case firstRefusing(Int, String)
        case keyed(String)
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
        let calls = OSAllocatedUnfairLock(initialState: 0)
        StubProtocol.register(host: host) { request in
            let call = calls.withLock { count in
                count += 1
                return count
            }
            switch server {
            case .answers:
                return (200, [:], Data(Self.answer.utf8))
            case .silent:
                return nil
            case .status(let status, let body):
                return (status, ["Retry-After": "90"], Data(body.utf8))
            case .firstRefusing(let status, let body):
                return call == 1 ? (status, [:], Data(body.utf8)) : (200, [:], Data(Self.answer.utf8))
            case .keyed(let key):
                return request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)"
                    ? (200, [:], Data(Self.answer.utf8)) : (401, [:], Data(#"{"message":"Invalid API Key"}"#.utf8))
            }
        }
    }

    private func host(of engine: Engine) -> String { engines.account(for: engine)?.host ?? "" }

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
        let file = try audio("long.wav")
        conversions.hold("long.wav")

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
        let uploading = model.importFiles([try audio("a.wav")])[0]
        try await wait { isUploading(uploading) }
        conversions.hold(MeetingStore.audioFile)
        let others = model.importFiles([try audio("b.wav"), try audio("c.wav")])
        try await wait { others.allSatisfy { model.jobs[$0]?.isImporting == false } }
        let queued = try #require(others.first(where: isQueued))
        let preparing = try #require(others.first { $0 != queued })
        #expect(model.jobs[preparing]?.step == .preparing(0))

        for id in [queued, preparing, uploading] {
            model.cancel(id)
            #expect(model.meeting(id)?.transcription.state == TranscriptionStatus.State.none)
            #expect(model.jobs[id] == nil)
        }

        #expect(model.meetings.count == 3)
        try await wait {
            try await store.meetings().allSatisfy { $0.transcription.state == TranscriptionStatus.State.none }
        }
        #expect(([uploading] + others).allSatisfy(hasAudio))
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

    @Test func removingTheSelectedEngineAsksOnlyWhenSomethingIsLost() async throws {
        let first = addEngine("First")
        let account = try #require(engines.account(for: first))
        let second = addEngine("Second", account: account)
        await model.load()
        let navigation = AppNavigation()
        navigation.openSettings(.engines)

        model.removeSelectedEngine(navigation)

        #expect(navigation.dialog == nil)
        #expect(engines.engine(second.id) == nil)
        #expect(engines.selectedEngine == first)

        model.removeSelectedEngine(navigation)

        #expect(navigation.dialog == .removeEngine(first.id))
        #expect(engines.engine(first.id) == first)
    }

    @Test func anEngineFromANewerBilbyCannotBeRemoved() async throws {
        let account = Account(name: "Service", baseURL: try #require(URL(string: "https://example.test/v1")))
        let engine = Engine(name: "Mini", accountID: account.id, model: "voxtral")
        let json = """
            {"formatVersion":2,"accounts":[{"id":"\(account.id)","name":"Service","baseURL":"\(account.baseURL)"}],
            "engines":[{"id":"\(engine.id)","name":"Mini","accountId":"\(account.id)","model":"voxtral","parameters":[]}],
            "defaultEngineId":"\(engine.id)"}
            """
        try Data(json.utf8).write(to: folder.appending(path: "engines.json"))
        await engines.load()
        let navigation = AppNavigation()
        navigation.openSettings(.engines)

        model.removeSelectedEngine(navigation)

        #expect(engines.settings.isReadOnly)
        #expect(navigation.dialog == nil)
        #expect(engines.selectedEngine?.id == engine.id)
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
        conversions.hold("a.wav")
        model.importFiles([try audio("a.wav"), try audio("b.wav")], navigation: navigation)
        #expect(navigation.dialog == .addEngine)
        #expect(navigation.settings == nil)
        #expect(Set(navigation.meetingsAwaitingEngine) == Set(model.meetings.map(\.id)))
        try await wait { model.jobs.count == 1 }
        let actions = model.meetings.map { model.card(for: $0, now: .now)?.action }
        #expect(actions.contains(.addEngine))

        model.transcribe(navigation.meetingsAwaitingEngine, with: addEngine("New"))
        conversions.release()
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
        #expect(card.action == .changeKey)
        #expect(card.secondary == .retry)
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
        #expect(model.selectedID == nil)
        #expect(model.meeting(interrupted.id) != nil)
    }

    @Test func launchOpensNoMeeting() async throws {
        try await store.create(
            Meeting(title: "Point", createdAt: .now, origin: .imported("p.m4a"), duration: 60))
        #expect(model.showsNoMeeting)

        await model.load()

        #expect(model.meetings.count == 1)
        #expect(model.selectedID == nil)
        #expect(model.showsNoMeeting)
    }

    @Test(arguments: [true, false])
    func aMeetingToReopenLeavesThePageBlankUntilTheListIsRead(isStillThere: Bool) async throws {
        let asked = Meeting(title: "Asked", createdAt: .distantPast, origin: .imported("a.m4a"), duration: 60)
        let newer = Meeting(title: "Newer", createdAt: .now, origin: .imported("n.m4a"), duration: 60)
        for meeting in isStillThere ? [asked, newer] : [newer] { try await store.create(meeting) }
        model.showAtNextLaunch(asked.id)

        let client = EngineClient(session: StubProtocol.session())
        let next = try Self.makeModel(
            engines: engines, store: store, client: client, folder: folder, said: said, convert: conversions.convert,
            notices: try .fake())
        #expect(!next.showsNoMeeting)
        await next.load()
        #expect(next.selectedID == (isStillThere ? asked.id : nil))
        #expect(next.showsNoMeeting != isStillThere)

        let later = try Self.makeModel(
            engines: engines, store: store, client: client, folder: folder, said: said, convert: conversions.convert,
            notices: try .fake())
        #expect(later.showsNoMeeting)
    }

    @Test(arguments: [true, false])
    func aNotificationClickedBeforeTheListIsReadOpensItsMeeting(isStillThere: Bool) async throws {
        let asked = Meeting(title: "Asked", createdAt: .now, origin: .imported("a.m4a"), duration: 60)
        if isStillThere { try await store.create(asked) }

        model.reveal(asked.id)
        #expect(!model.showsNoMeeting)
        await model.load()

        #expect(model.selected?.id == (isStillThere ? asked.id : nil))
        #expect(model.showsNoMeeting != isStillThere)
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

    @Test func aRecordingIsNotTakenForAnEmptyList() async throws {
        await model.load()
        #expect(model.hasNoMeetings)

        model.startsRecording(UUID())
        #expect(!model.hasNoMeetings)

        model.recordingDidNotStart()
        #expect(model.hasNoMeetings)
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

    private func answer(_ text: String, on engine: Engine) {
        let body = #"{"text":"\#(text)","segments":[{"start":0,"end":1.2,"text":"\#(text)","speaker":"speaker_0"}]}"#
        StubProtocol.register(host: host(of: engine)) { _ in (200, [:], Data(body.utf8)) }
    }

    private func transcribed(_ name: String = "point.wav", by engine: Engine) async throws -> Meeting {
        await model.load()
        let id = model.importFiles([try audio(name)])[0]
        try await wait { model.jobs.isEmpty }
        let meeting = try #require(model.meeting(id))
        #expect(meeting.transcription.state == .done)
        await model.read(meeting)
        return meeting
    }

    private func shownText(of id: UUID) -> [String]? {
        model.text(of: id)?.passages.map(\.text)
    }

    private func readAgain(_ id: UUID) async throws {
        await model.read(try #require(model.meeting(id)))
    }

    private func stored(
        _ title: String, version: Int = 1, result: TranscriptionResult?, transcript: String?
    ) async throws -> UUID {
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var meeting = Meeting(id: id, title: title, createdAt: .distantPast, origin: .imported("a.m4a"), duration: 60)
        meeting.transcription = TranscriptionStatus(state: result == nil ? .none : .done, result: result)
        var json = String(decoding: try BilbyJSON.encoder().encode(meeting), as: UTF8.self)
        json = json.replacingOccurrences(of: "\"formatVersion\" : 1", with: "\"formatVersion\" : \(version)")
        try Data(json.utf8).write(to: folder.appending(path: MeetingStore.meetingFile))
        if let transcript {
            try Data(transcript.utf8).write(to: folder.appending(path: MeetingStore.transcriptFile))
        }
        return id
    }

    private func result(_ timing: Timing = .segment) -> TranscriptionResult {
        TranscriptionResult(
            engine: EngineReference(name: "Home server", baseURL: URL(filePath: "/"), model: "whisper"), timing: timing,
            finishedAt: .distantPast, elapsed: 4)
    }

    private func transcriptFile(_ timing: Timing = .segment, version: Int = 1) -> String {
        #"{"formatVersion":\#(version),"createdAt":"2026-12-11T09:41:12Z","engine":{"name":"Home server","baseURL":"http://192.168.1.40:8000/v1","model":"whisper"},"timing":"\#(timing.rawValue)","segments":[{"start":0,"end":3,"text":"Merci d’être là."}]}"#
    }

    @Test func aTranscriptIsReadOffTheMainActorAndShownAfterItsHeader() async throws {
        let engine = addEngine("Mini")
        let meeting = try await transcribed(by: engine)

        #expect(shownText(of: meeting.id) == ["Hello"])
        #expect(model.card(for: meeting, now: .now) == nil)
        #expect(model.canRetranscribe(meeting))
        #expect(model.facts(of: meeting).contains(localized("1 voice")))
    }

    @Test func transcribingAgainKeepsTheOldTextUntilTheNewOneArrives() async throws {
        let first = addEngine("Mini")
        let second = addEngine("Large")
        let meeting = try await transcribed(by: first)
        answer("Bonjour", on: second)
        engines.makeDefault(second)

        model.retranscribe(meeting.id, navigation: AppNavigation())
        engines.makeDefault(first)

        #expect(model.jobs[meeting.id]?.engineID == second.id)
        #expect(shownText(of: meeting.id) == ["Hello"])
        #expect(model.card(for: try #require(model.meeting(meeting.id)), now: .now)?.action == .cancel)
        try await wait { model.jobs.isEmpty }
        try await readAgain(meeting.id)

        #expect(shownText(of: meeting.id) == ["Bonjour"])
        #expect(model.meeting(meeting.id)?.transcription.result?.engine.name == "Large")
    }

    @Test func aCancelledRetranscriptionLeavesTheTranscriptAsItWas() async throws {
        let engine = addEngine("Mini")
        let meeting = try await transcribed(by: engine)
        set(host(of: engine), to: .silent)

        model.retranscribe(meeting.id, navigation: AppNavigation())
        try await wait { StubProtocol.requests(for: host(of: engine)).count == 2 }
        model.cancel(meeting.id)

        let kept = try #require(model.meeting(meeting.id))
        #expect(kept.transcription.state == .done)
        #expect(kept.transcription.result == meeting.transcription.result)
        #expect(model.card(for: kept, now: .now) == nil)
        try await readAgain(meeting.id)
        #expect(shownText(of: meeting.id) == ["Hello"])
        try await wait {
            try await store.meetings().first?.transcription == meeting.transcription
        }
        #expect(try await store.transcript(for: meeting.id)?.text == "Hello")
    }

    @Test func aFailedRetranscriptionShowsItsErrorAboveTheTranscriptItKept() async throws {
        let engine = addEngine("Mini")
        let meeting = try await transcribed(by: engine)
        set(host(of: engine), to: .status(500, "busy"))

        model.retranscribe(meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }
        try await readAgain(meeting.id)

        let failed = try #require(model.meeting(meeting.id))
        #expect(failed.transcription.state == .failed)
        #expect(failed.transcription.result == meeting.transcription.result)
        #expect(shownText(of: meeting.id) == ["Hello"])
        let card = try #require(model.card(for: failed, now: .now))
        #expect(card.isFailure)
        #expect(card.action == .retry)
        #expect(model.rowStatus(of: failed) == .failure(localized("Service down")))
        #expect(try await store.transcript(for: meeting.id)?.text == "Hello")
    }

    @Test func transcribingAgainWithoutEngineAsksForOneAndWaitsForIt() async throws {
        let id = try await stored("Démo client", result: result(), transcript: transcriptFile())
        await model.load()
        await engines.load()
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)

        #expect(navigation.dialog == .addEngine)
        #expect(navigation.meetingsAwaitingEngine == [id])
        #expect(model.jobs.isEmpty)
    }

    @Test func aTranscriptWithoutTimingSaysSoAndOffersToTranscribeAgain() async throws {
        let id = try await stored("Démo client", result: result(.none), transcript: transcriptFile(.none))
        await model.load()
        let meeting = try #require(model.meeting(id))
        await model.read(meeting)

        let card = try #require(model.card(for: meeting, now: .now))
        #expect(card.isWarning)
        #expect(card.title == localized("No timing"))
        #expect(
            card.note
                == localized("\("Home server") didn’t return any timing: the transcript doesn’t follow the audio."))
        #expect(card.action == .retranscribe)
        #expect(model.text(of: id)?.passages.allSatisfy { $0.time == nil } == true)
    }

    @Test func transcribingAgainSaysWhereTheAudioGoesAndWarnsWhenTheEngineIsTheSame() async throws {
        let id = try await stored("Démo client", result: result(.none), transcript: transcriptFile(.none))
        let other = addEngine("Mini")
        await model.load()
        let meeting = try #require(model.meeting(id))
        await model.read(meeting)
        let account = try #require(engines.account(for: other))

        let elsewhere = try #require(model.card(for: meeting, now: .now))
        #expect(elsewhere.note.hasSuffix(localized("It will go to \(AudioRoute.place(of: account)).")))

        engines.makeDefault(addEngine("Home server"))
        let same = try #require(model.card(for: meeting, now: .now))
        #expect(
            same.note.hasSuffix(
                localized("To get timing, choose another engine at the bottom left, then transcribe again.")))
    }

    @Test(arguments: [nil, "{\"formatVersion\":1,\"segm"])
    func aLostOrDamagedTranscriptOffersToTranscribeAgain(file: String?) async throws {
        let id = try await stored("Démo client", result: result(), transcript: file)
        await model.load()
        let meeting = try #require(model.meeting(id))
        await model.read(meeting)

        #expect(model.reading(of: id) == (file == nil ? .missing : .unreadable))
        let card = try #require(model.card(for: meeting, now: .now))
        #expect(card.isFailure)
        #expect(card.action == .retranscribe)
        #expect(model.canRetranscribe(meeting))
    }

    @Test func aMeetingFromANewerBilbyIsReadOnly() async throws {
        let id = try await stored("Futur", version: 2, result: result(), transcript: transcriptFile())
        await model.load()
        let meeting = try #require(model.meeting(id))
        await model.read(meeting)

        #expect(shownText(of: id) == ["Merci d’être là."])
        #expect(!model.canRetranscribe(meeting))
        #expect(model.card(for: meeting, now: .now)?.title == localized("Read only"))
        #expect(model.card(for: meeting, now: .now)?.action == nil)
    }

    @Test func aTranscriptFromANewerBilbyIsNeitherShownNorReplaced() async throws {
        addEngine("Mini")
        let id = try await stored("Futur", result: result(), transcript: transcriptFile(version: 2))
        await model.load()
        let meeting = try #require(model.meeting(id))
        await model.read(meeting)

        #expect(model.reading(of: id) == .newer)
        #expect(!model.canRetranscribe(meeting))
        model.retranscribe(id, navigation: AppNavigation())
        #expect(model.jobs.isEmpty)
        #expect(model.card(for: meeting, now: .now)?.action == nil)
    }

    @Test func copyingPutsThePlainTextOnThePasteboardAndSaysSo() async throws {
        model.pasteboard = NSPasteboard(name: NSPasteboard.Name("bilby-tests-\(UUID().uuidString)"))
        defer { model.pasteboard.releaseGlobally() }
        let engine = addEngine("Mini")
        let meeting = try await transcribed(by: engine)

        model.copyTranscript(of: meeting.id)

        #expect(model.pasteboard.string(forType: .string) == "\(localized("Voice \(1)")) · 0:00\nHello\n")
        #expect(model.copiedID == meeting.id)
        #expect(said.withLock { $0.last } == localized("Transcript copied"))
        try await wait { model.copiedID == nil }
    }

    @Test func switchingMeetingsNeverShowsTheTextOfAnother() async throws {
        let other = try await stored("Autre", result: result(), transcript: transcriptFile())
        let engine = addEngine("Mini")
        let first = try await transcribed(by: engine)

        #expect(model.text(of: first.id) != nil)
        await model.read(try #require(model.meeting(other)))

        #expect(model.text(of: first.id) == nil)
        #expect(shownText(of: other) == ["Merci d’être là."])
    }

    private func card(of id: UUID) throws -> StatusCard {
        try #require(model.meeting(id).flatMap { model.card(for: $0, now: .now) })
    }

    private func status(of id: UUID) -> TranscriptionStatus.State? {
        model.meeting(id)?.transcription.state
    }

    private func storedState(of id: UUID) async throws -> TranscriptionStatus.State? {
        try await store.meetings().first { $0.id == id }?.transcription.state
    }

    @Test func aNewKeyFromTheCardRetriesEveryMeetingItsAccountRefused() async throws {
        let engine = addEngine("Mini", .keyed("new-key"))
        let account = try #require(engines.account(for: engine))
        let twin = engines.add(
            Engine(name: "Small", accountID: account.id, model: "small"), account: account, key: nil, testing: false)
        let other = addEngine("Other", .status(401, ""))
        await model.load()
        let ids = model.importFiles([try audio("a.wav"), try audio("b.wav")])
        try await wait { model.jobs.isEmpty }
        engines.makeDefault(other)
        let elsewhere = model.importFiles([try audio("c.wav")])[0]
        try await wait { model.jobs.isEmpty }
        engines.makeDefault(engine)
        model.transcribe([ids[1]], with: twin)
        try await wait { model.jobs.isEmpty }

        #expect(try card(of: ids[1]).action == .changeKey)
        #expect(try card(of: elsewhere).action == .retry)
        let navigation = AppNavigation()
        model.selectedID = ids[0]
        model.perform(.changeKey, on: ids[0], navigation: navigation)
        #expect(navigation.dialog == .repairKey(engine.id))
        #expect(Set(model.waitingForKey(of: engine).map(\.id)) == Set(ids))

        model.saveKey("new-key", andRetryWith: engine)
        try await wait { model.jobs.isEmpty }

        #expect(ids.allSatisfy { status(of: $0) == .done })
        #expect(model.meeting(ids[1])?.transcription.result?.engine.name == "Small")
        #expect(status(of: elsewhere) == .failed)
        #expect(engines.keyEndings[account.id] == "-key")
    }

    @Test func aKeyChangedInTheSettingsForgetsTheRefusalOnDiskToo() async throws {
        let engine = addEngine("Mini", .status(401, ""))
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        engines.changeKey("fresh", testing: engine)
        await model.diskWorkDone(for: id)

        #expect(status(of: id) == TranscriptionStatus.State.none)
        #expect(try await storedState(of: id) == TranscriptionStatus.State.none)
        #expect(try card(of: id).action == .transcribe)
    }

    @Test func anUploadTooLargeIsLimitedThenSentAgainWithoutATryAgain() async throws {
        let engine = addEngine("Home", .firstRefusing(413, ""))
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        let card = try card(of: id)
        #expect(card.action == .limitAndRetry(TranscriptionProblem.safeUploadLimit))
        #expect(card.secondary == nil)
        #expect(card.note.contains(Wording.megabytes(Int64(TranscriptionProblem.safeUploadLimit))))

        model.perform(.limitAndRetry(TranscriptionProblem.safeUploadLimit), on: id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        #expect(engines.engine(engine.id)?.uploadLimit == TranscriptionProblem.safeUploadLimit)
        #expect(status(of: id) == .done)
    }

    @Test func anUploadStillTooLargeUnderTheLimitHalvesItAgain() async throws {
        let engine = addEngine("Home", .status(413, ""))
        var limited = engine
        limited.uploadLimit = 10_000_000
        engines.update(limited)
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        let action = try #require(try card(of: id).action)
        #expect(action.starts)
        model.perform(action, on: id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        #expect(engines.engine(engine.id)?.uploadLimit == 5_000_000)
    }

    @Test func settingsFromANewerBilbyNeverOfferATryAgainThatCannotWork() async throws {
        let account = Account(name: "Home", baseURL: URL(string: "https://home.test/v1") ?? URL(filePath: "/"))
        let engine = Engine(name: "Home", accountID: account.id, model: "whisper", uploadLimit: 25_000_000)
        let accountJSON = #"{"id":"\#(account.id)","name":"Home","baseURL":"\#(account.baseURL)"}"#
        let engineJSON =
            #"{"id":"\#(engine.id)","name":"Home","accountId":"\#(account.id)","model":"whisper","parameters":[],"uploadLimit":25000000}"#
        let json =
            #"{"formatVersion":2,"accounts":[\#(accountJSON)],"engines":[\#(engineJSON)],"defaultEngineId":"\#(engine.id)"}"#
        try Data(json.utf8).write(to: folder.appending(path: "engines.json"))
        let id = try await stored("Atelier", result: nil, transcript: nil)
        let engineID = engine.id
        _ = try await store.update(id) {
            $0.transcription = TranscriptionStatus(
                state: .failed, error: .tooLarge, httpStatus: 413, engineID: engineID)
        }
        await engines.load()
        await model.load()
        #expect(engines.settings.isReadOnly)

        let card = try card(of: id)
        #expect(!card.actions.contains(.retry))
    }

    @Test func editingTheEngineFromACardSaysWhy() async throws {
        let engine = addEngine("Mini", .status(400, #"{"message":"bad model"}"#))
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        let navigation = AppNavigation()
        model.perform(.editEngine, on: id, navigation: navigation)

        #expect(navigation.editedEngine == engine.id)
        #expect(navigation.editReason?.contains("bad model") == true)
    }

    @Test func aNewKeyThatRetriesMeetingsSaysSo() async throws {
        let engine = addEngine("Mini", .keyed("new-key"))
        await model.load()
        model.importFiles([try audio("a.wav"), try audio("b.wav")])
        try await wait { model.jobs.isEmpty }

        model.saveKey("new-key", andRetryWith: engine)

        #expect(said.withLock { $0.last } == localized("\(2) transcriptions started again"))
    }

    @Test func thePromiseOfANoticeFollowsTheMacsSettings() async throws {
        addEngine("Mini")
        await model.load()
        await model.notices.refresh()
        #expect(model.notices.promisesNotice)

        center.set(.denied)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        try await wait { !model.notices.promisesNotice }
    }

    @Test func aRefusedRequestQuotesTheServerWithoutTheKeyAndOpensTheEngine() async throws {
        let engine = addEngine("Mini", .status(400, #"{"message":"Model voxtral unknown for key-Mini, see docs"}"#))
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }

        let card = try card(of: id)
        let quote = try #require(card.quote)
        #expect(quote.contains("Model voxtral unknown for"))
        #expect(!quote.contains("key-Mini"))
        #expect(card.action == .editEngine)
        #expect(card.secondary == .retry)
        let file = try String(contentsOf: store.url(of: MeetingStore.meetingFile, for: id), encoding: .utf8)
        #expect(!file.contains("unknown"))

        let navigation = AppNavigation()
        model.perform(.editEngine, on: id, navigation: navigation)
        #expect(navigation.settings == .engines)
        #expect(navigation.editedEngine == engine.id)
        #expect(engines.selectedEngine?.id == engine.id)
        navigation.closeSettings()
        #expect(navigation.editedEngine == nil)
    }

    @Test func changingTheModelForgetsARefusedRequestButNotAnOutage() async throws {
        let engine = addEngine("Mini", .status(400, #"{"message":"bad model"}"#))
        let down = addEngine("Down", .status(503, ""))
        await model.load()
        let refused = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }
        engines.makeDefault(down)
        let outage = model.importFiles([try audio("b.wav")])[0]
        try await wait { model.jobs.isEmpty }

        var renamed = engine
        renamed.name = "Renamed"
        engines.update(renamed)
        #expect(status(of: refused) == .failed)

        var changed = renamed
        changed.model = "voxtral-small"
        engines.update(changed)
        var other = down
        other.model = "other"
        engines.update(other)

        #expect(status(of: refused) == TranscriptionStatus.State.none)
        #expect(model.serverAnswers[refused] == nil)
        #expect(status(of: outage) == .failed)
    }

    @Test func audioThatVanishedIsNamedAndShownInTheFinder() async throws {
        let engine = addEngine("Mini")
        let meeting = try await transcribed(by: engine)
        try FileManager.default.removeItem(at: store.audioURL(for: meeting.id))

        model.retranscribe(meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        let card = try card(of: meeting.id)
        #expect(card.title == localized("Bilby can’t read the audio of this meeting"))
        #expect(!card.note.hasPrefix(localized("The audio is kept. \("")")))
        #expect(card.action == .showInFinder)
        #expect(card.secondary == .retry)
    }

    @Test func aTranscriptionAsksForNotificationsWhenItStartsNeverAtLaunch() async throws {
        addEngine("Mini")
        await model.load()
        await model.notices.waitForPermission()
        #expect(center.requests == 0)

        model.importFiles([try audio("a.wav")])
        try await wait { model.jobs.isEmpty }
        await model.notices.waitForPermission()

        #expect(center.requests == 1)
        #expect(model.notices.permission == .allowed)
    }

    @Test func theEndIsToldOnlyWhenBilbyIsNotInFront() async throws {
        let engine = addEngine("Mini")
        frontmost.isFrontmost = true
        let meeting = try await transcribed(by: engine)
        await model.notices.waitForPosts()
        #expect(center.posted.isEmpty)

        frontmost.isFrontmost = false
        model.retranscribe(meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }
        await model.notices.waitForPosts()

        let length = Wording.audioLength(meeting.duration)
        #expect(
            center.posted == [
                Notice(
                    subject: .transcription, meetingID: meeting.id, title: "Point",
                    body: localized("Transcript ready · \(length) of audio"))
            ])
    }

    @Test func aStoppedTranscriptionIsToldWithItsCause() async throws {
        let engine = addEngine("Mini", .status(401, ""))
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { model.jobs.isEmpty }
        await model.notices.waitForPosts()

        #expect(center.posted.map(\.meetingID) == [id])
        #expect(center.posted.first?.body == localized("Transcription stopped: key refused by \(host(of: engine))"))
    }

    private func waitUntilTranscribing(_ id: UUID) async throws {
        try await wait { isUploading(id) }
        model.jobs[id]?.step = .transcribing(since: .now, chunk: 1, plan: UploadPlan(sizes: [1]))
    }

    @Test func noticesTurnedOffAreNeitherAskedForNorSentNorPromised() async throws {
        addEngine("Slow", .silent)
        model.notices.tellsTranscriptions = false
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await waitUntilTranscribing(id)

        #expect(try !card(of: id).note.contains(localized("You can do something else, Bilby will let you know.")))
        model.cancel(id)
        await model.notices.waitForPermission()
        #expect(center.requests == 0)
        #expect(center.posted.isEmpty)
    }

    @Test func theCardPromisesANoticeOnlyWhenMacOSAllowsIt() async throws {
        addEngine("Slow", .silent)
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await waitUntilTranscribing(id)
        await model.notices.waitForPermission()
        let promise = localized("You can do something else, Bilby will let you know.")
        #expect(try card(of: id).note.contains(promise))

        center.set(.denied)
        await model.notices.refresh()

        #expect(try !card(of: id).note.contains(promise))
        model.cancel(id)
    }

    @Test func aRetryAfterUnreadableAudioSaysWhereTheAudioWouldGo() async throws {
        let local = addEngine("Local")
        let meeting = try await transcribed(by: local)
        try FileManager.default.removeItem(at: store.audioURL(for: meeting.id))
        model.retranscribe(meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        let cloud = addEngine("Cloud")
        engines.makeDefault(cloud)

        let card = try card(of: meeting.id)
        #expect(card.actions.contains(.retry))
        #expect(card.note.contains(AudioRoute.place(of: try #require(engines.account(for: cloud)))))
    }

    @Test func aRefusalOfAKeyAlreadyReplacedIsNotBlamedOnTheNewOne() async throws {
        let engine = addEngine("Mini", .keyed("new-key"))
        StubProtocol.hold(host: host(of: engine))
        await model.load()
        let id = model.importFiles([try audio("a.wav")])[0]
        try await wait { isUploading(id) }

        engines.changeKey("new-key", of: engine)
        StubProtocol.release(host: host(of: engine))
        try await wait { model.jobs.isEmpty }
        await model.diskWorkDone(for: id)

        #expect(status(of: id) == TranscriptionStatus.State.none)
        #expect(try await storedState(of: id) == TranscriptionStatus.State.none)
    }
}
