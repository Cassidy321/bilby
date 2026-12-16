import BilbyCore
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage

@Suite(.scratch)
struct MeetingStoreTests {
    private let root = Scratch.folder.appending(path: "tests")
    private let store: MeetingStore

    init() {
        store = MeetingStore(root: root)
    }

    private func meeting(_ title: String, at seconds: TimeInterval) -> Meeting {
        Meeting(title: title, createdAt: Date(timeIntervalSince1970: seconds), origin: .imported("\(title).m4a"))
    }

    @Test func listsMeetingsNewestFirst() async throws {
        try await store.create(meeting("Older", at: 100))
        try await store.create(meeting("Newer", at: 200))

        #expect(try await store.meetings().map(\.title) == ["Newer", "Older"])
    }

    @Test func meetingsOfTheSameImportKeepTheirOrder() async throws {
        for title in ["Appel 10", "Appel 2", "Appel 1"] {
            try await store.create(meeting(title, at: 100))
        }

        #expect(try await store.meetings().map(\.title) == ["Appel 1", "Appel 2", "Appel 10"])
    }

    @Test func emptyWhenTheFolderDoesNotExistYet() async throws {
        #expect(try await store.meetings().isEmpty)
    }

    @Test func updatesChangeOnlyWhatTheyTouch() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)

        let updated = try await store.update(stored.id) { $0.title = "Weekly sync" }

        #expect(updated.title == "Weekly sync")
        #expect(try await store.meetings().first == updated)
    }

    @Test func concurrentUpdatesAreAllKept() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)

        async let renamed = store.update(stored.id) { $0.title = "Weekly sync" }
        async let measured = store.update(stored.id) { $0.duration = 2537 }
        async let started = store.update(stored.id) { $0.transcription = TranscriptionStatus(state: .running) }
        _ = try await (renamed, measured, started)

        let reloaded = try #require(try await store.meetings().first)
        #expect(reloaded.title == "Weekly sync")
        #expect(reloaded.duration == 2537)
        #expect(reloaded.transcription.state == .running)
    }

    @Test func updatingAMissingMeetingFails() async throws {
        let missing = UUID()
        await #expect(throws: MeetingStoreError.notFound(missing)) {
            try await store.update(missing) { $0.title = "Ghost" }
        }
    }

    @Test func skipsAFolderItCannotRead() async throws {
        try await store.create(meeting("Good", at: 100))
        let broken = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appending(path: MeetingStore.meetingFile))

        #expect(try await store.meetings().map(\.title) == ["Good"])
    }

    @Test func aMeetingFromANewerBilbyIsListedButNeverOverwritten() async throws {
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json =
            #"{"formatVersion":2,"id":"\#(id.uuidString)","title":"From the future","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"}}"#
        try Data(json.utf8).write(to: folder.appending(path: MeetingStore.meetingFile))

        let future = try #require(try await store.meetings().first)
        #expect(future.isReadOnly)
        await #expect(throws: MeetingStoreError.newerFormat(id)) {
            try await store.update(id) { $0.title = "Renamed" }
        }
    }

    @Test func storesTheTranscriptAndTheRawResponse() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        let transcript = Transcript(
            createdAt: Date(timeIntervalSince1970: 200),
            engine: EngineReference(
                name: "Voxtral mini", baseURL: try #require(URL(string: "https://api.mistral.ai/v1")),
                model: "voxtral-mini-transcribe-3"),
            timing: .segment,
            segments: [Segment(start: 0, end: 1.2, speaker: "speaker_1", text: "Bon, on commence.")]
        )
        let first = Data(#"{"text":"Bon, on commence.","n":12345678901234567}"#.utf8)
        let second = Data(#"{"text":"Suite.","ok":true}"#.utf8)

        try await store.saveTranscript(
            transcript,
            responses: [EngineResponse(offset: 0, body: first), EngineResponse(offset: 3900.5, body: second)],
            for: stored.id)

        #expect(try await store.transcript(for: stored.id) == transcript)
        let raw = try String(contentsOf: store.url(of: MeetingStore.rawTranscriptFile, for: stored.id), encoding: .utf8)
        #expect(raw.contains(#""response" : {"text":"Bon, on commence.","n":12345678901234567}"#))
        #expect(raw.contains(#""formatVersion" : 1"#))
        let reread = try await store.engineResponses(for: stored.id)
        #expect(reread.map(\.offset) == [0, 3900.5])
        #expect(String(decoding: reread[1].body, as: UTF8.self).contains("Suite."))
        #expect(reread.allSatisfy { $0.track == nil && $0.map == nil })
        #expect(!raw.contains("track") && !raw.contains("map"))
    }

    @Test func theAnswersOfACallKeepTheirTrackAndTimes() async throws {
        let stored = meeting("Appel", at: 100)
        try await store.create(stored)
        let body = Data(#"{"text":"Oui."}"#.utf8)
        let map = TimeMap(joining: [10..<150, 900..<1_201], framesPerSecond: 100)
        let engine = EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m")

        try await store.saveTranscript(
            Transcript(createdAt: .now, engine: engine, timing: .segment, segments: []),
            responses: [
                EngineResponse(offset: 0, body: body, track: .microphone, map: map),
                EngineResponse(offset: 2.5, body: body, track: .system, map: map),
            ], for: stored.id)

        let reread = try await store.engineResponses(for: stored.id)
        #expect(reread.map(\.track) == [.microphone, .system])
        #expect(reread.map(\.map) == [map, map])
        #expect(reread.map(\.offset) == [0, 2.5])
    }

    @Test func aMeetingThatCannotBeWrittenIsReportedAsNotSaved() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: store.folder(for: stored.id).path)

        do {
            try await store.update(stored.id) { $0.title = "Weekly sync" }
            Issue.record("Writing into a read-only folder succeeded")
        } catch {
            #expect(ImportFailure(error) == .notSaved)
        }
    }

    @Test func aTranscriptionCutByAQuitIsResetAtLaunch() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.update(stored.id) { $0.transcription = TranscriptionStatus(state: .running) }

        #expect(try await store.resetInterruptedTranscriptions() == [stored.id])
        #expect(try await store.meetings().first?.transcription.state == TranscriptionStatus.State.none)
    }

    private func transcript(model: String) throws -> Transcript {
        Transcript(
            createdAt: Date(timeIntervalSince1970: 200),
            engine: EngineReference(
                name: "Voxtral mini", baseURL: try #require(URL(string: "https://api.example.com/v1")), model: model),
            timing: .segment,
            segments: [Segment(start: 0, end: 1.2, speaker: "speaker_1", text: "Bon, on commence.")]
        )
    }

    @Test func aRetranscriptionCutByAQuitGoesBackToTheTranscriptItHad() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        let result = TranscriptionResult(
            engine: try transcript(model: "first").engine, timing: .segment, voices: 2,
            finishedAt: Date(timeIntervalSince1970: 300), elapsed: 12)
        try await store.update(stored.id) {
            $0.transcription = TranscriptionStatus(state: .running, engineID: UUID(), result: result)
        }

        try await store.resetInterruptedTranscriptions()

        let reset = try #require(try await store.meetings().first)
        #expect(reset.transcription.state == .done)
        #expect(reset.transcription.result == result)
    }

    @Test func aTranscriptFromANewerBilbyIsNeitherReadNorOverwritten() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        let future = Data(#"{"formatVersion":2,"passages":[]}"#.utf8)
        let file = store.url(of: MeetingStore.transcriptFile, for: stored.id)
        try future.write(to: file)

        await #expect(throws: MeetingStoreError.newerFormat(stored.id)) {
            _ = try await store.transcript(for: stored.id)
        }
        await #expect(throws: MeetingStoreError.newerFormat(stored.id)) {
            try await store.saveTranscript(try transcript(model: "older"), responses: [], for: stored.id)
        }
        #expect(try Data(contentsOf: file) == future)
    }

    @Test func anUnreadableTranscriptIsAnErrorNotAMissingOne() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try Data("{\"formatVersion\":1,\"segm".utf8).write(
            to: store.url(of: MeetingStore.transcriptFile, for: stored.id))

        await #expect(throws: (any Error).self) {
            _ = try await store.transcript(for: stored.id)
        }
    }

    @Test func aMeetingThatWasWaitingIsResetAtLaunch() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.update(stored.id) { $0.transcription = TranscriptionStatus(state: .queued) }

        try await store.resetInterruptedTranscriptions()

        #expect(try await store.meetings().first?.transcription.state == TranscriptionStatus.State.none)
    }

    @Test func launchCleanupNeverRemovesAFinishedMeetingOrOneFromANewerBilby() async throws {
        var finished = meeting("Audio moved away", at: 100)
        finished.duration = 60
        try await store.create(finished)
        let newer = UUID()
        let folder = store.folder(for: newer)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json =
            #"{"formatVersion":2,"id":"\#(newer.uuidString)","title":"From the future","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"}}"#
        try Data(json.utf8).write(to: folder.appending(path: MeetingStore.meetingFile))

        #expect(try await store.discardIncompleteImports().isEmpty)
        #expect(try await store.meetings().count == 2)
    }

    @Test func noTranscriptBeforeTranscription() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        #expect(try await store.transcript(for: stored.id) == nil)
    }

    @Test func aMeetingWithAFailureOrResultThisVersionDoesNotKnowIsStillListed() async throws {
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json =
            #"{"formatVersion":1,"id":"\#(id.uuidString)","title":"Later","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":60,"transcription":{"state":"failed","error":"quotaExceeded","result":{"timing":"phoneme"}}}"#
        try Data(json.utf8).write(to: folder.appending(path: MeetingStore.meetingFile))

        let meeting = try #require(try await store.meetings().first)
        #expect(meeting.transcription.state == .failed)
        #expect(meeting.transcription.error == nil)
        #expect(meeting.transcription.result == nil)
    }

    private func deleted() throws -> [String] {
        guard FileManager.default.fileExists(atPath: store.deletedRoot.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: store.deletedRoot.path)
    }

    @Test func recentlyDeletedMeetingsLiveNextToTheMeetings() {
        #expect(store.deletedRoot.path == root.deletingLastPathComponent().appending(path: "Deleted").path)
        #expect(MeetingStore().deletedRoot.path.hasSuffix("Bilby/Deleted"))
    }

    @Test func aDeletedMeetingLeavesWithAllItsFilesAndComesBack() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try Data("audio".utf8).write(to: store.audioURL(for: stored.id))
        let date = Date(timeIntervalSince1970: 5_000)

        try await store.moveToTrash(stored.id, at: date)

        #expect(try await store.meetings().isEmpty)
        #expect(try await store.recentlyDeleted().map(\.deletedAt) == [date])
        #expect(
            Set(try FileManager.default.contentsOfDirectory(atPath: store.deletedFolder(for: stored.id).path)) == [
                MeetingStore.meetingFile, MeetingStore.audioFile,
            ])
        #expect(try await store.putBack(stored.id) == stored)
        #expect(try await store.meetings() == [stored])
        #expect(try await store.recentlyDeleted().isEmpty)
        #expect(try Data(contentsOf: store.audioURL(for: stored.id)) == Data("audio".utf8))
        #expect(try deleted().isEmpty)
    }

    @Test func theDeletionDateIsWrittenInTheMeetingFileAndRemovedWhenPutBack() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)

        try await store.moveToTrash(stored.id, at: Date(timeIntervalSince1970: 1_796_981_400))
        let file = store.deletedFolder(for: stored.id).appending(path: MeetingStore.meetingFile)
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("\"deletedAt\" : \"2026-12-11T"))

        _ = try await store.putBack(stored.id)
        let back = try Data(contentsOf: store.url(of: MeetingStore.meetingFile, for: stored.id))
        #expect(!String(decoding: back, as: UTF8.self).contains("deletedAt"))
    }

    @Test func aMeetingAlreadyPutBackIsKept() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.moveToTrash(stored.id, at: .now)

        #expect(try await store.putBack(stored.id) == stored)
        #expect(try await store.putBack(stored.id) == stored)
    }

    @Test func aMeetingNoLongerInRecentlyDeletedCannotComeBack() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.moveToTrash(stored.id, at: .now)
        try FileManager.default.removeItem(at: store.deletedFolder(for: stored.id))

        await #expect(throws: MeetingStoreError.notFound(stored.id)) { try await store.putBack(stored.id) }
        #expect(try await store.meetings().isEmpty)
    }

    @Test func aMissingMeetingIsNotDeleted() async throws {
        let id = UUID()
        await #expect(throws: MeetingStoreError.notFound(id)) { try await store.moveToTrash(id, at: .now) }
    }

    @Test func aMeetingThatCannotLeaveKeepsNoDeletionDate() async throws {
        let blocked = MeetingStore(root: root, deletedRoot: Scratch.folder.appending(path: "blocked"))
        try Data().write(to: blocked.deletedRoot)
        let stored = meeting("Weekly", at: 100)
        try await blocked.create(stored)

        await #expect(throws: (any Error).self) { try await blocked.moveToTrash(stored.id, at: .now) }

        #expect(try await blocked.meetings() == [stored])
        let file = try Data(contentsOf: blocked.url(of: MeetingStore.meetingFile, for: stored.id))
        #expect(!String(decoding: file, as: UTF8.self).contains("deletedAt"))
    }

    @Test func aMeetingFromANewerBilbyIsDeletedAndPutBackUntouched() async throws {
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json =
            #"{"formatVersion":2,"id":"\#(id.uuidString)","title":"From the future","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"}}"#
        try Data(json.utf8).write(to: folder.appending(path: MeetingStore.meetingFile))
        let date = Date(timeIntervalSince1970: 1_796_981_400)

        try await store.moveToTrash(id, at: date)

        #expect(try await store.recentlyDeleted().first?.deletedAt == date)
        let file = store.deletedFolder(for: id).appending(path: MeetingStore.meetingFile)
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == json)
        #expect(try await store.putBack(id).title == "From the future")
        #expect(
            String(decoding: try Data(contentsOf: folder.appending(path: MeetingStore.meetingFile)), as: UTF8.self)
                == json)
    }

    @Test func recentlyDeletedListsTheLastDeletedFirst() async throws {
        let older = meeting("Older", at: 100)
        let newer = meeting("Newer", at: 200)
        for meeting in [older, newer] { try await store.create(meeting) }

        try await store.moveToTrash(newer.id, at: Date(timeIntervalSince1970: 1_000))
        try await store.moveToTrash(older.id, at: Date(timeIntervalSince1970: 2_000))

        #expect(try await store.recentlyDeleted().map(\.title) == ["Older", "Newer"])
    }

    @Test func erasingRemovesOnlyThatMeetingForGood() async throws {
        let first = meeting("First", at: 100)
        let second = meeting("Second", at: 200)
        for meeting in [first, second] {
            try await store.create(meeting)
            try await store.moveToTrash(meeting.id, at: .now)
        }

        try await store.erase(first.id)
        try await store.erase(first.id)

        #expect(try await store.recentlyDeleted().map(\.id) == [second.id])
        await #expect(throws: MeetingStoreError.notFound(first.id)) { try await store.putBack(first.id) }
    }

    @Test func aDeletedMeetingKeepsItsTranscriptReadable() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.saveTranscript(try transcript(model: "m"), responses: [], for: stored.id)

        try await store.moveToTrash(stored.id, at: .now)

        #expect(try await store.transcript(for: stored.id) == (try transcript(model: "m")))
        #expect(
            await store.fileToShow(for: stored.id).deletingLastPathComponent() == store.deletedFolder(for: stored.id))
    }

    @Test func aDeletedMeetingNeverStaysInATranscriptionThatWasRunning() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.update(stored.id) { $0.transcription = TranscriptionStatus(state: .running) }

        try await store.moveToTrash(stored.id, at: .now)

        #expect(try await store.recentlyDeleted().first?.transcription.state == TranscriptionStatus.State.none)
        #expect(try await store.putBack(stored.id).transcription.state == TranscriptionStatus.State.none)
    }

    @Test func aDeletionDateLeftInMeetingsIsIgnored() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try await store.update(stored.id) { $0.deletedAt = Date(timeIntervalSince1970: 300) }

        #expect(try await store.meetings() == [stored])
    }
}
