import BilbyCore
import BilbyEngines
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyUI

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
final class MeetingEditsTests {
    nonisolated private static let answer =
        #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello","speaker":"speaker_0"}]}"#

    private let folder = Scratch.folder.appending(path: "edits")
    private let trash: URL
    private let client = EngineClient(session: StubProtocol.session())
    private let engines: EnginesModel
    private let said = OSAllocatedUnfairLock(initialState: [String]())
    private let undo = UndoManager()
    private var store: MeetingStore
    private var model: MeetingsModel

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        trash = folder.appending(path: "Trash")
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder),
            defaults: try Scratch.defaults())
        store = MeetingStore(root: folder.appending(path: "Meetings"), trash: .folder(trash))
        model = MeetingsModel(engines: engines, transcriber: Transcriber(store: store)) { _, _ in }
        use(store)
        undo.groupsByEvent = false
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func use(_ store: MeetingStore) {
        self.store = store
        let said = said
        model = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(store: store, client: client, workFolder: folder.appending(path: "upload"))
        ) { text, _ in said.withLock { $0.append(text) } }
        model.undoManager = undo
    }

    @discardableResult
    private func addEngine(answering: Bool) -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        StubProtocol.register(host: host) { _ in answering ? (200, [:], Data(Self.answer.utf8)) : nil }
        return engines.add(
            Engine(name: "Mini", accountID: account.id, model: "voxtral"), account: account, key: "key",
            testing: false)
    }

    @discardableResult
    private func stored(_ titles: String...) async throws -> [Meeting] {
        var meetings: [Meeting] = []
        for (index, title) in titles.enumerated() {
            let meeting = Meeting(
                title: title, createdAt: Date(timeIntervalSince1970: 1_000_000 - Double(index) * 3600),
                origin: .imported("\(title).m4a"), duration: 60)
            try await store.create(meeting)
            try Data("audio".utf8).write(to: store.audioURL(for: meeting.id))
            meetings.append(meeting)
        }
        await model.load()
        return meetings
    }

    private func audio(_ name: String, seconds: Double = 1) throws -> URL {
        let url = TestAudio.temporaryURL(name)
        try TestAudio.tonesWithSilence(at: url, parts: [(seconds, true)])
        return url
    }

    private func undoable(_ action: () -> Void) {
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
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

    private func titleOnDisk(_ id: UUID) async -> String? {
        try? await store.meetings().first { $0.id == id }?.title
    }

    private func trashed() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: trash.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
    }

    private func isUploading(_ id: UUID) -> Bool {
        if case .uploading = model.jobs[id]?.step { true } else { false }
    }

    @Test func aNewTitleShowsAtOnceAndIsSavedWithoutItsSpaces() async throws {
        let meeting = try await stored("Appel 01").first
        let id = try #require(meeting?.id)

        undoable { model.rename(id, to: "  Point budget\n") }

        #expect(model.meeting(id)?.title == "Point budget")
        try await wait { await titleOnDisk(id) == "Point budget" }
    }

    @Test func anEmptyTitleKeepsTheOldOne() async throws {
        let id = try #require(try await stored("Appel 01").first?.id)

        model.rename(id, to: " \n ")

        #expect(model.meeting(id)?.title == "Appel 01")
        #expect(!undo.canUndo)
        #expect(await titleOnDisk(id) == "Appel 01")
    }

    @Test func aRenameThatCannotBeSavedBringsBackTheOldTitleWithAMessage() async throws {
        let id = try #require(try await stored("Appel 01").first?.id)
        let meetingFolder = store.folder(for: id)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: meetingFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: meetingFolder.path) }

        undoable { model.rename(id, to: "Point budget") }

        #expect(model.meeting(id)?.title == "Point budget")
        try await wait { model.failure != nil }
        #expect(model.meeting(id)?.title == "Appel 01")
        #expect(model.failure?.hasPrefix(localized("Bilby couldn’t rename “\("Appel 01")”: \("")")) == true)
        #expect(await titleOnDisk(id) == "Appel 01")
    }

    @Test func twoRenamesThatCannotBeSavedShowTheTitleOnDisk() async throws {
        let id = try #require(try await stored("Appel 01").first?.id)
        let meetingFolder = store.folder(for: id)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: meetingFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: meetingFolder.path) }

        undoable { model.rename(id, to: "Point budget") }
        undoable { model.rename(id, to: "Point budget T1") }
        await model.diskWorkDone(for: id)

        #expect(model.meeting(id)?.title == "Appel 01")
        #expect(await titleOnDisk(id) == "Appel 01")
    }

    @Test func aMeetingFromANewerBilbyIsNotRenamed() async throws {
        let id = UUID()
        let meetingFolder = store.folder(for: id)
        try FileManager.default.createDirectory(at: meetingFolder, withIntermediateDirectories: true)
        let json =
            #"{"formatVersion":2,"id":"\#(id.uuidString)","title":"From the future","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"},"chapters":[1]}"#
        try Data(json.utf8).write(to: meetingFolder.appending(path: MeetingStore.meetingFile))
        await model.load()
        let meeting = try #require(model.meeting(id))

        model.startRenaming(id)
        model.rename(id, to: "Renamed")

        #expect(!model.canRename(meeting))
        #expect(model.renamingID == nil)
        #expect(model.meeting(id)?.title == "From the future")
        #expect(!undo.canUndo)
        let file = try Data(contentsOf: meetingFolder.appending(path: MeetingStore.meetingFile))
        #expect(String(decoding: file, as: UTF8.self) == json)
    }

    @Test func renamingCanBeUndoneAndRedone() async throws {
        let id = try #require(try await stored("Appel 01").first?.id)

        undoable { model.rename(id, to: "Point budget") }
        #expect(undo.undoActionName == localized("Rename"))
        undo.undo()

        #expect(model.meeting(id)?.title == "Appel 01")
        try await wait { await titleOnDisk(id) == "Appel 01" }
        undo.redo()
        #expect(model.meeting(id)?.title == "Point budget")
        try await wait { await titleOnDisk(id) == "Point budget" }
        await model.diskWorkDone(for: id)
    }

    @Test func quickRenamesAreSavedInTheOrderTheyWereMade() async throws {
        let id = try #require(try await stored("Appel 01").first?.id)

        for index in 1...20 { undoable { model.rename(id, to: "Title \(index)") } }
        undoable { model.rename(id, to: "Last") }

        try await wait { await titleOnDisk(id) == "Last" }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await titleOnDisk(id) == "Last")
    }

    @Test func aRenameDuringTheImportIsSavedWhenTheImportEnds() async throws {
        await model.load()
        let id = model.importFiles([try audio("appel-01.wav", seconds: 30)])[0]

        undoable { model.rename(id, to: "Point budget") }
        try await wait { model.jobs.isEmpty }

        #expect(model.meeting(id)?.title == "Point budget")
        try await wait { await titleOnDisk(id) == "Point budget" }
        #expect(model.meeting(id)?.duration ?? 0 > 29)
    }

    @Test func aRenameDuringTheTranscriptionIsKeptWhenItEnds() async throws {
        await model.load()
        let id = model.importFiles([try audio("appel-01.wav")])[0]
        try await wait { model.jobs.isEmpty }
        let engine = addEngine(answering: true)

        model.transcribe([id], with: engine)
        undoable { model.rename(id, to: "Point budget") }
        try await wait { model.jobs.isEmpty }

        #expect(model.meeting(id)?.transcription.state == .done)
        #expect(model.meeting(id)?.title == "Point budget")
        #expect(try await store.meetings().first?.title == "Point budget")
        #expect(try await store.meetings().first?.transcription.state == .done)
    }

    @Test func aTrashedMeetingLeavesTheListAtOnceAndTheNextOneIsSelected() async throws {
        let meetings = try await stored("Lundi", "Mardi", "Mercredi")
        model.selectedID = meetings[1].id
        let focusRequests = model.listFocusRequests

        undoable { model.moveToTrash(meetings[1].id) }

        #expect(model.meetings.map(\.title) == ["Lundi", "Mercredi"])
        #expect(model.selectedID == meetings[2].id)
        #expect(model.listFocusRequests == focusRequests + 1)
        #expect(said.withLock { $0 }.last == localized("\("Mardi") moved to the Trash"))
        #expect(undo.undoActionName == localized("Move to Trash"))
        try await wait { try trashed().count == 1 }
        #expect(try await store.meetings().map(\.title) == ["Lundi", "Mercredi"])
    }

    @Test func trashingTheLastMeetingSelectsTheOneAbove() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        model.selectedID = meetings[1].id

        undoable { model.moveToTrash(meetings[1].id) }

        #expect(model.selectedID == meetings[0].id)
        undoable { model.moveToTrash(meetings[0].id) }
        #expect(model.selectedID == nil)
        for meeting in meetings { await model.diskWorkDone(for: meeting.id) }
    }

    @Test func undoPutsATrashedMeetingBackAndRedoTrashesItAgain() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        model.selectedID = meetings[0].id

        undoable { model.moveToTrash(meetings[1].id) }
        undo.undo()

        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        #expect(model.selectedID == meetings[1].id)
        #expect(said.withLock { $0 }.last == localized("\("Mardi") put back"))
        try await wait { try await store.meetings().count == 2 && trashed().isEmpty }
        #expect(try Data(contentsOf: store.audioURL(for: meetings[1].id)) == Data("audio".utf8))

        undo.redo()
        #expect(model.meetings.map(\.title) == ["Lundi"])
        try await wait { try await store.meetings().count == 1 && trashed().count == 1 }
    }

    @Test func undoingRightAwayWaitsForTheFolderToReachTheTrash() async throws {
        let meetings = try await stored("Lundi")

        for _ in 1...5 {
            undoable { model.moveToTrash(meetings[0].id) }
            undo.undo()
        }

        try await wait { try await store.meetings().count == 1 && trashed().isEmpty }
        #expect(model.meetings.map(\.id) == [meetings[0].id])
        #expect(model.failure == nil)
        await model.diskWorkDone(for: meetings[0].id)
    }

    @Test func aMeetingPutBackShowsItsTranscriptAtOnce() async throws {
        let meeting = try #require(try await stored("Lundi").first)
        let transcript = Transcript(
            createdAt: .now, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
            timing: .segment, segments: [Segment(start: 0, end: 1, speaker: "speaker_1", text: "Bonjour")])
        try await store.saveTranscript(transcript, responses: [], for: meeting.id)
        undoable { model.moveToTrash(meeting.id) }
        try await wait { try trashed().count == 1 }

        undo.undo()
        await model.read(try #require(model.meeting(meeting.id)))

        #expect(model.text(of: meeting.id)?.passages.map(\.text) == ["Bonjour"])
    }

    @Test func undoAfterRenameThenTrashBringsBackTheMeetingThenItsTitle() async throws {
        let id = try #require(try await stored("Appel 01").first?.id)

        undoable { model.rename(id, to: "Point budget") }
        undoable { model.moveToTrash(id) }
        try await wait { try trashed().count == 1 }
        let inTrash = try #require(try trashed().first)
        let saved = try Data(contentsOf: inTrash.appending(path: MeetingStore.meetingFile))
        #expect(try BilbyJSON.decoder().decode(Meeting.self, from: saved).title == "Point budget")

        undo.undo()
        #expect(model.meeting(id)?.title == "Point budget")
        undo.undo()
        #expect(model.meeting(id)?.title == "Appel 01")
        try await wait { await titleOnDisk(id) == "Appel 01" }
    }

    @Test func aMeetingThatCannotGoToTheTrashComesBackWithAMessage() async throws {
        use(MeetingStore(root: folder.appending(path: "Meetings"), trash: .failing))
        let meetings = try await stored("Lundi", "Mardi")

        undoable { model.moveToTrash(meetings[0].id) }

        #expect(model.meetings.map(\.title) == ["Mardi"])
        try await wait { model.failure != nil }
        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        #expect(try await store.meetings().count == 2)
    }

    @Test func aMeetingNoLongerInTheTrashLeavesAgainWithAMessage() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        undoable { model.moveToTrash(meetings[0].id) }
        try await wait { try trashed().count == 1 }
        try FileManager.default.removeItem(at: try #require(try trashed().first))

        undo.undo()

        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        try await wait { model.failure != nil }
        #expect(model.meetings.map(\.title) == ["Mardi"])
        #expect(model.failure?.hasPrefix(localized("Bilby couldn’t put “\("Lundi")” back: \("")")) == true)
    }

    @Test func trashingDuringTheImportStopsItAndUndoImportsTheFileAgain() async throws {
        await model.load()
        let file = try audio("appel-01.wav", seconds: 600)
        let id = model.importFiles([file])[0]
        try await wait { model.meeting(id)?.duration ?? 0 > 0 }

        undoable { model.moveToTrash(id) }

        #expect(model.meetings.isEmpty)
        #expect(model.jobs.isEmpty)
        try await wait { !FileManager.default.fileExists(atPath: store.folder(for: id).path) }
        #expect(try trashed().isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(model.refusedImports.isEmpty)

        undo.undo()

        #expect(model.meeting(id)?.title == "Appel 01")
        #expect(model.jobs[id]?.isImporting == true)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.duration ?? 0 > 599)
        #expect(FileManager.default.fileExists(atPath: store.audioURL(for: id).path))
        #expect(model.refusedImports.isEmpty)
    }

    @Test func trashingDuringTheTranscriptionStopsItBeforeTheFolderLeaves() async throws {
        addEngine(answering: false)
        await model.load()
        let id = model.importFiles([try audio("appel-01.wav")])[0]
        try await wait { isUploading(id) }

        undoable { model.moveToTrash(id) }

        #expect(model.meetings.isEmpty)
        #expect(model.jobs.isEmpty)
        try await wait { try trashed().count == 1 }
        let inTrash = try #require(try trashed().first)
        let saved = try Data(contentsOf: inTrash.appending(path: MeetingStore.meetingFile))
        #expect(try BilbyJSON.decoder().decode(Meeting.self, from: saved).transcription.state == .none)

        undo.undo()
        try await wait { try await store.meetings().count == 1 }
        let back = try #require(model.meeting(id))
        #expect(back.transcription.state == .none)
        #expect(model.canTranscribe(back))
    }

    @Test func aMeetingPutBackFromTheFinderShowsAtTheNextLaunch() async throws {
        let meetings = try await stored("Lundi")
        undoable { model.moveToTrash(meetings[0].id) }
        try await wait { try trashed().count == 1 }

        try FileManager.default.moveItem(at: try #require(try trashed().first), to: store.folder(for: meetings[0].id))
        use(store)
        await model.load()

        #expect(model.meetings.map(\.title) == ["Lundi"])
    }

    @Test func renamingIsOneAtATimeAndStopsWhenTheMeetingLeaves() async throws {
        let meetings = try await stored("Lundi", "Mardi")

        model.startRenaming(meetings[1].id)
        #expect(model.renamingID == meetings[1].id)
        #expect(model.selectedID == meetings[1].id)
        model.endRenaming(meetings[0].id, keeping: "Ignored")
        #expect(model.meeting(meetings[0].id)?.title == "Lundi")
        model.endRenaming(meetings[1].id, keeping: nil)
        #expect(model.renamingID == nil)
        #expect(model.meeting(meetings[1].id)?.title == "Mardi")

        model.startRenaming(meetings[1].id)
        undoable { model.moveToTrash(meetings[1].id) }
        #expect(model.renamingID == nil)
        await model.diskWorkDone(for: meetings[1].id)
    }
}
