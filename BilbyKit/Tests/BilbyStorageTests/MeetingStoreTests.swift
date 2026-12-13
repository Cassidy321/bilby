import BilbyCore
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage

struct MeetingStoreTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "bilby-tests-\(UUID().uuidString)")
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

    private var trash: URL { root.deletingLastPathComponent().appending(path: "\(root.lastPathComponent)-trash") }

    private func storeWithTrash() -> MeetingStore {
        MeetingStore(root: root, trash: .folder(trash))
    }

    @Test func aTrashedMeetingLeavesWithAllItsFilesAndComesBack() async throws {
        let store = storeWithTrash()
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        try Data("audio".utf8).write(to: store.audioURL(for: stored.id))

        let trashed = try #require(try await store.moveToTrash(stored.id))

        #expect(try await store.meetings().isEmpty)
        #expect(
            Set(try FileManager.default.contentsOfDirectory(atPath: trashed.path)) == [
                MeetingStore.meetingFile, MeetingStore.audioFile,
            ])
        #expect(try await store.putBack(stored.id, from: trashed) == stored)
        #expect(try await store.meetings() == [stored])
        #expect(try Data(contentsOf: store.audioURL(for: stored.id)) == Data("audio".utf8))
        #expect(!FileManager.default.fileExists(atPath: trashed.path))
    }

    @Test func aMeetingAlreadyPutBackFromTheFinderIsKept() async throws {
        let store = storeWithTrash()
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        let trashed = try #require(try await store.moveToTrash(stored.id))
        try FileManager.default.moveItem(at: trashed, to: store.folder(for: stored.id))

        #expect(try await store.putBack(stored.id, from: trashed) == stored)
        #expect(try await store.putBack(stored.id, from: nil) == stored)
    }

    @Test func aMeetingNoLongerInTheTrashCannotComeBack() async throws {
        let store = storeWithTrash()
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        let trashed = try #require(try await store.moveToTrash(stored.id))
        try FileManager.default.removeItem(at: trashed)

        await #expect(throws: CocoaError.self) { try await store.putBack(stored.id, from: trashed) }
        await #expect(throws: MeetingStoreError.notFound(stored.id)) { try await store.putBack(stored.id, from: nil) }
        #expect(try await store.meetings().isEmpty)
    }

    @Test func aMissingMeetingIsNotTrashed() async throws {
        let id = UUID()
        await #expect(throws: MeetingStoreError.notFound(id)) { try await storeWithTrash().moveToTrash(id) }
    }

    @Test func theSystemTrashGivesBackWhereTheFolderWent() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bilby-trash-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: MeetingStore.meetingFile))

        let trashed = try #require(try MeetingTrash.system.move(folder))
        defer { try? FileManager.default.removeItem(at: trashed) }

        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: trashed.appending(path: MeetingStore.meetingFile).path))
    }
}
