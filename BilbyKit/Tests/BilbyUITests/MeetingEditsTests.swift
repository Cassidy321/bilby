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
final class MeetingEditsTests {
    nonisolated private static let answer =
        #"{"text":"Hello","segments":[{"start":0,"end":1.2,"text":"Hello","speaker":"speaker_0"}]}"#

    private let folder = Scratch.folder.appending(path: "edits")
    private let client = EngineClient(session: StubProtocol.session())
    private let engines: EnginesModel
    private let said = OSAllocatedUnfairLock(initialState: [String]())
    private let undo = UndoManager()
    private let conversions = Conversions()
    private var store: MeetingStore
    private var model: MeetingsModel

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder),
            defaults: try Scratch.defaults())
        store = MeetingStore(root: folder.appending(path: "Meetings"))
        model = MeetingsModel(engines: engines, transcriber: Transcriber(store: store), notices: try .fake()) { _, _ in
        }
        use(store)
        undo.groupsByEvent = false
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func use(_ store: MeetingStore) {
        self.store = store
        let said = said
        model = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: client, workFolder: folder.appending(path: "upload"),
                convert: conversions.convert),
            notices: model.notices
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

    private func undoable(_ action: () -> Void) {
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }

    private func titleOnDisk(_ id: UUID) async -> String? {
        try? await store.meetings().first { $0.id == id }?.title
    }

    private func trashed() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: store.deletedRoot.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: store.deletedRoot, includingPropertiesForKeys: nil)
    }

    private func saveTranscript(for id: UUID) async throws {
        let transcript = Transcript(
            createdAt: .now, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
            timing: .segment, segments: [Segment(start: 0, end: 1, speaker: "speaker_1", text: "Bonjour")])
        try await store.saveTranscript(transcript, responses: [], for: id)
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
        #expect(model.deleted.map(\.title) == ["Mardi"])
        #expect(model.hasRecentlyDeleted)
        #expect(said.withLock { $0 }.last == localized("\("Mardi") moved to Recently Deleted"))
        #expect(undo.undoActionName == localized("Delete"))
        try await wait { try trashed().count == 1 }
        #expect(try await store.meetings().map(\.title) == ["Lundi", "Mercredi"])
        #expect(try await store.recentlyDeleted().map(\.title) == ["Mardi"])
    }

    @Test func trashingTheLastMeetingSelectsTheOneAbove() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        model.selectedID = meetings[1].id

        undoable { model.moveToTrash(meetings[1].id) }

        #expect(model.selectedID == meetings[0].id)
        #expect(!model.showsNoMeeting)
        undoable { model.moveToTrash(meetings[0].id) }
        #expect(model.selectedID == nil)
        #expect(model.showsNoMeeting)
        model.show(.recentlyDeleted)
        #expect(!model.showsNoMeeting)
        for meeting in meetings { await model.diskWorkDone(for: meeting.id) }
    }

    @Test func undoPutsATrashedMeetingBackAndRedoTrashesItAgain() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        model.selectedID = meetings[0].id

        undoable { model.moveToTrash(meetings[1].id) }
        undo.undo()

        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        #expect(model.selectedID == meetings[1].id)
        #expect(said.withLock { $0 }.last == localized("\("Mardi") recovered"))
        #expect(model.deleted.isEmpty)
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
        try await saveTranscript(for: meeting.id)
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
        let blocked = folder.appending(path: "Blocked")
        try Data().write(to: blocked)
        use(MeetingStore(root: folder.appending(path: "Meetings"), deletedRoot: blocked))
        let meetings = try await stored("Lundi", "Mardi")

        undoable { model.moveToTrash(meetings[0].id) }

        #expect(model.meetings.map(\.title) == ["Mardi"])
        #expect(model.deleted.map(\.title) == ["Lundi"])
        try await wait { model.failure != nil }
        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        #expect(model.deleted.isEmpty)
        #expect(model.failure?.hasPrefix(localized("Bilby couldn’t delete “\("Lundi")”: \("")")) == true)
        #expect(try await store.meetings().count == 2)
    }

    @Test func aMeetingErasedBeforeItCouldLeaveComesBackWithAMessage() async throws {
        let blocked = folder.appending(path: "Blocked")
        try Data().write(to: blocked)
        use(MeetingStore(root: folder.appending(path: "Meetings"), deletedRoot: blocked))
        let meetings = try await stored("Lundi", "Mardi")

        undoable { model.moveToTrash(meetings[0].id) }
        model.erase([meetings[0].id])
        await model.diskWorkDone(for: meetings[0].id)

        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        #expect(model.failure?.hasPrefix(localized("Bilby couldn’t delete “\("Lundi")”: \("")")) == true)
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
        #expect(model.failure?.hasPrefix(localized("Bilby couldn’t recover “\("Lundi")”: \("")")) == true)
    }

    @Test func trashingDuringTheImportStopsItAndUndoImportsTheFileAgain() async throws {
        await model.load()
        let file = try audio("appel-01.wav", seconds: 2)
        conversions.hold("appel-01.wav")
        let id = model.importFiles([file])[0]
        try await wait { model.meeting(id)?.duration ?? 0 > 0 }

        undoable { model.moveToTrash(id) }

        #expect(model.meetings.isEmpty)
        #expect(model.deleted.isEmpty)
        #expect(model.jobs.isEmpty)
        try await wait { !FileManager.default.fileExists(atPath: store.folder(for: id).path) }
        #expect(try trashed().isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(model.refusedImports.isEmpty)

        conversions.release()
        undo.undo()

        #expect(model.meeting(id)?.title == "Appel 01")
        #expect(model.jobs[id]?.isImporting == true)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.duration ?? 0 > 1.9)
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
        #expect(
            said.withLock { $0 }.last == localized("\("Appel 01") moved to Recently Deleted. Transcription cancelled."))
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

    @Test func aDeletedMeetingIsListedAgainAtTheNextLaunchAndCanBePutBack() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        undoable { model.moveToTrash(meetings[0].id) }
        try await wait { try trashed().count == 1 }

        use(store)
        await model.load()

        #expect(model.meetings.map(\.title) == ["Mardi"])
        #expect(model.deleted.map(\.title) == ["Lundi"])
        #expect(model.deleted.first?.deletedAt != nil)
        undoable { model.putBack(meetings[0].id) }
        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi"])
        #expect(model.deleted.isEmpty)
        try await wait { try await store.meetings().count == 2 && trashed().isEmpty }
    }

    @Test func puttingBackFromRecentlyDeletedStaysThereAndCanBeUndone() async throws {
        let meetings = try await stored("Lundi", "Mardi", "Mercredi")
        undoable { model.moveToTrash(meetings[0].id, at: .now.addingTimeInterval(-60)) }
        undoable { model.moveToTrash(meetings[1].id, at: .now.addingTimeInterval(-30)) }
        model.show(.recentlyDeleted)
        #expect(model.section == .recentlyDeleted)
        #expect(model.deletedSelectionID == meetings[1].id)

        let focusRequests = model.listFocusRequests
        undoable { model.putBack(meetings[1].id) }

        #expect(model.section == .recentlyDeleted)
        #expect(model.listFocusRequests == focusRequests + 1)
        #expect(model.deletedSelectionID == meetings[0].id)
        #expect(model.meetings.map(\.title) == ["Mardi", "Mercredi"])
        #expect(undo.undoActionName == localized("Recover"))
        undo.undo()
        #expect(model.deleted.map(\.title) == ["Mardi", "Lundi"])
        #expect(undo.redoActionName == localized("Recover"))
        try await wait { try trashed().count == 2 }
    }

    @Test func theSectionGoesBackToMeetingsWhenRecentlyDeletedEmpties() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        model.show(.recentlyDeleted)
        #expect(model.section == .meetings)
        undoable { model.moveToTrash(meetings[0].id) }
        model.show(.recentlyDeleted)
        let focusRequests = model.listFocusRequests

        undoable { model.putBack(meetings[0].id) }

        #expect(model.section == .meetings)
        #expect(!model.hasRecentlyDeleted)
        #expect(model.selectedID == meetings[0].id)
        #expect(model.listFocusRequests > focusRequests)
        await model.diskWorkDone(for: meetings[0].id)
    }

    @Test func theTrashButtonGoesToRecentlyDeletedAndBackToTheOpenMeeting() async throws {
        let meetings = try await stored("Lundi", "Mardi", "Mercredi")
        undoable { model.moveToTrash(meetings[0].id) }
        model.open(meetings[2].id)
        let focusRequests = model.listFocusRequests

        model.toggleRecentlyDeleted(focusingList: true)
        #expect(model.section == .recentlyDeleted)
        #expect(model.shownMeeting?.id == meetings[0].id)
        #expect(model.listFocusRequests == focusRequests + 1)

        model.toggleRecentlyDeleted(focusingList: false)
        #expect(model.section == .meetings)
        #expect(model.shownMeeting?.id == meetings[2].id)
        #expect(model.listFocusRequests == focusRequests + 1)
        await model.diskWorkDone(for: meetings[0].id)
    }

    @Test func theTrashButtonStaysOnTheMeetingsWhenNothingWasDeleted() async throws {
        let meetings = try await stored("Lundi")
        model.open(meetings[0].id)

        model.toggleRecentlyDeleted(focusingList: false)

        #expect(!model.hasRecentlyDeleted)
        #expect(model.section == .meetings)
        #expect(model.shownMeeting?.id == meetings[0].id)
    }

    @Test func importingFromRecentlyDeletedShowsTheMeetings() async throws {
        let meetings = try await stored("Lundi")
        undoable { model.moveToTrash(meetings[0].id) }
        model.show(.recentlyDeleted)

        let id = model.importFiles([try audio("appel-01.wav")])[0]

        #expect(model.section == .meetings)
        #expect(model.selectedID == id)
        try await wait { model.jobs.isEmpty }
    }

    @Test func recoveringAllBringsEveryMeetingBackAndUndoDeletesThemAgain() async throws {
        let meetings = try await stored("Lundi", "Mardi", "Mercredi")
        undoable { model.moveToTrash(meetings[0].id, at: .now.addingTimeInterval(-60)) }
        undoable { model.moveToTrash(meetings[1].id, at: .now.addingTimeInterval(-30)) }
        model.show(.recentlyDeleted)

        undoable { model.putBackAll() }

        #expect(model.meetings.map(\.title) == ["Lundi", "Mardi", "Mercredi"])
        #expect(model.deleted.isEmpty)
        #expect(model.section == .meetings)
        #expect(model.selectedID == meetings[1].id)
        #expect(said.withLock { $0 }.last == localized("\(2) meetings recovered"))
        #expect(undo.undoActionName == localized("Recover All"))
        try await wait { try await store.meetings().count == 3 && trashed().isEmpty }

        undo.undo()

        #expect(model.meetings.map(\.title) == ["Mercredi"])
        #expect(model.deleted.count == 2)
        try await wait { try trashed().count == 2 }
    }

    @Test func erasingRemovesTheMeetingsForGoodAndForgetsTheirUndo() async throws {
        let meetings = try await stored("Lundi", "Mardi", "Mercredi")
        undoable { model.rename(meetings[0].id, to: "Point budget") }
        undoable { model.moveToTrash(meetings[0].id) }
        undoable { model.moveToTrash(meetings[1].id) }
        model.show(.recentlyDeleted)

        model.erase([meetings[1].id])

        #expect(model.deleted.map(\.title) == ["Point budget"])
        #expect(said.withLock { $0 }.last == localized("\("Mardi") deleted forever"))
        try await wait { try trashed().map(\.lastPathComponent) == [meetings[0].id.uuidString] }
        undo.undo()
        #expect(model.meeting(meetings[0].id)?.title == "Point budget")
        undo.undo()
        #expect(model.meeting(meetings[0].id)?.title == "Lundi")
        #expect(!undo.canUndo)
        #expect(model.meeting(meetings[1].id) == nil)
        await model.diskWorkDone(for: meetings[0].id)
    }

    @Test func erasingEverythingEmptiesRecentlyDeleted() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        for meeting in meetings { undoable { model.moveToTrash(meeting.id) } }
        model.show(.recentlyDeleted)

        model.erase(model.deleted.map(\.id))

        #expect(model.deleted.isEmpty)
        #expect(model.section == .meetings)
        #expect(said.withLock { $0 }.last == localized("\(2) meetings deleted forever"))
        #expect(!undo.canUndo)
        try await wait { try trashed().isEmpty }
        for meeting in meetings { await model.diskWorkDone(for: meeting.id) }
        #expect(try trashed().isEmpty)
        #expect(try await store.meetings().isEmpty)
    }

    @Test func aMeetingDeletedMoreThanThirtyDaysAgoIsErasedAtLaunch() async throws {
        let meetings = try await stored("Lundi", "Mardi")
        try await store.moveToTrash(meetings[0].id, at: .now.addingTimeInterval(-31 * 86_400))
        try await store.moveToTrash(meetings[1].id, at: .now.addingTimeInterval(-2 * 86_400))

        use(store)
        await model.load()

        #expect(model.deleted.map(\.title) == ["Mardi"])
        try await wait { try trashed().map(\.lastPathComponent) == [meetings[1].id.uuidString] }
    }

    @Test func aMeetingWhoseTimeRunsOutWhileBilbyIsOpenIsErased() async throws {
        let meetings = try await stored("Lundi")
        undoable { model.moveToTrash(meetings[0].id) }
        try await wait { try trashed().count == 1 }

        model.eraseExpired(now: .now.addingTimeInterval(29 * 86_400))
        #expect(model.deleted.count == 1)
        model.eraseExpired(now: .now.addingTimeInterval(31 * 86_400))

        #expect(model.deleted.isEmpty)
        #expect(!undo.canUndo)
        try await wait { try trashed().isEmpty }
    }

    @Test func aDeletedMeetingShowsItsTranscriptButCannotBeRenamed() async throws {
        let meeting = try #require(try await stored("Lundi").first)
        try await saveTranscript(for: meeting.id)
        undoable { model.moveToTrash(meeting.id) }
        let deleted = try #require(model.deletedMeeting(meeting.id))

        await model.read(deleted)
        model.startRenaming(meeting.id)

        #expect(model.text(of: meeting.id)?.passages.map(\.text) == ["Bonjour"])
        #expect(!model.canRename(deleted))
        #expect(model.renamingID == nil)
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
