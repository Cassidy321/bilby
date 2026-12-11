import BilbyCore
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
        let raw = Data(#"{"text":"Bon, on commence."}"#.utf8)

        try await store.saveTranscript(transcript, raw: raw, for: stored.id)

        #expect(try await store.transcript(for: stored.id) == transcript)
        #expect(try Data(contentsOf: store.url(of: MeetingStore.rawTranscriptFile, for: stored.id)) == raw)
    }

    @Test func noTranscriptBeforeTranscription() async throws {
        let stored = meeting("Weekly", at: 100)
        try await store.create(stored)
        #expect(try await store.transcript(for: stored.id) == nil)
    }
}
