import BilbyCore
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage

@Suite(.scratch)
struct StoredEditsTests {
    private let root = Scratch.folder.appending(path: "edits")
    private let store: MeetingStore
    private let created = Date(timeIntervalSince1970: 1_796_982_072)
    private let camille = VoiceLabel(track: .system, speaker: "speaker_1")

    init() {
        store = MeetingStore(root: root)
    }

    private func transcript(at date: Date? = nil, timing: Timing = .segment) -> Transcript {
        Transcript(
            createdAt: date ?? created,
            engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "mini"), timing: timing,
            segments: [
                Segment(start: 0, end: 2, track: .system, speaker: "speaker_1", text: "On commence."),
                Segment(start: 2, end: 4, track: .microphone, text: "Oui."),
            ])
    }

    private func meeting() async throws -> UUID {
        let meeting = Meeting(title: "Appel", createdAt: created, origin: Origin(kind: .recorded))
        try await store.create(meeting)
        try await store.saveTranscript(transcript(), responses: [], for: meeting.id)
        return meeting.id
    }

    private func file(_ name: String, of id: UUID) -> URL {
        store.url(of: name, for: id)
    }

    private func names() -> Edits {
        Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(.microphone, "Alix")
    }

    @Test func noFileMeansNothingWasEdited() async throws {
        let id = try await meeting()

        #expect(await store.edits(for: id, fitting: transcript()) == .absent)
        #expect(await store.writtenEdits(of: [id]).isEmpty)
    }

    @Test func savedNamesAreReadBack() async throws {
        let id = try await meeting()

        try await store.save(names(), for: id, settingAside: false)

        #expect(await store.edits(for: id, fitting: transcript()) == .edits(names()))
        #expect(await store.writtenEdits(of: [id]) == [id: .edits(names())])
        let json = try String(contentsOf: file(MeetingStore.editsFile, of: id), encoding: .utf8)
        #expect(json.contains(#""name" : "Camille""#))
    }

    @Test func editsOfAnotherTranscriptOrThatAreNotJSONDoNotFit() async throws {
        let id = try await meeting()
        try await store.save(names(), for: id, settingAside: false)

        #expect(await store.edits(for: id, fitting: transcript(at: created.addingTimeInterval(1))) == .doesNotFit)
        try Data("{ pas du JSON".utf8).write(to: file(MeetingStore.editsFile, of: id))
        #expect(await store.edits(for: id, fitting: transcript()) == .doesNotFit)
        #expect(await store.writtenEdits(of: [id]) == [id: .doesNotFit])
    }

    @Test func editsFromANewerBilbyAreNeitherReadNorOverwritten() async throws {
        let id = try await meeting()
        let newer = Data(#"{"formatVersion":2,"transcriptCreatedAt":"2026-12-11T09:41:12Z","voices":[]}"#.utf8)
        try newer.write(to: file(MeetingStore.editsFile, of: id))

        #expect(await store.edits(for: id, fitting: transcript()) == .newer)
        await #expect(throws: MeetingStoreError.newerFormat(id)) {
            try await store.save(names(), for: id, settingAside: false)
        }
        #expect(try Data(contentsOf: file(MeetingStore.editsFile, of: id)) == newer)
    }

    @Test func editsThatCannotBeReadNowAreNotMissingOnes() async throws {
        let id = try await meeting()
        try await store.save(names(), for: id, settingAside: false)
        let edits = file(MeetingStore.editsFile, of: id)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: edits.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: edits.path) }

        #expect(await store.edits(for: id, fitting: transcript()) == .unreadable)
        #expect(await store.writtenEdits(of: [id]) == [id: .unreadable])
    }

    @Test func editsAreNotWrittenOnATranscriptThatChanged() async throws {
        let id = try await meeting()
        try await store.save(names(), for: id, settingAside: false)
        let stale = Edits(transcriptCreatedAt: created.addingTimeInterval(-60)).naming(camille, "Lina")

        await #expect(throws: EditsError.transcriptChanged) {
            try await store.save(stale, for: id, settingAside: false)
        }
        #expect(await store.edits(for: id, fitting: transcript()) == .edits(names()))
    }

    @Test func aFileThatDoesNotFitIsSetAsideNeverOverAnotherOne() async throws {
        let id = try await meeting()
        for content in ["un", "deux"] {
            try Data(content.utf8).write(to: file(MeetingStore.editsFile, of: id))
            try await store.save(names(), for: id, settingAside: true)
        }
        try await store.save(names(), for: id, settingAside: false)

        #expect(try String(contentsOf: file("edits.old.json", of: id), encoding: .utf8) == "un")
        #expect(try String(contentsOf: file("edits.old 2.json", of: id), encoding: .utf8) == "deux")
        #expect(!FileManager.default.fileExists(atPath: file("edits.old 3.json", of: id).path))
        #expect(await store.edits(for: id, fitting: transcript()) == .edits(names()))
    }

    @Test func aNewTranscriptionKeepsOnlyTheMicrophoneName() async throws {
        let id = try await meeting()
        try await store.save(names(), for: id, settingAside: false)
        let again = transcript(at: created.addingTimeInterval(600))

        try await store.saveTranscript(again, responses: [], for: id)

        let expected = Edits(transcriptCreatedAt: again.createdAt).naming(.microphone, "Alix")
        #expect(await store.edits(for: id, fitting: again) == .edits(expected))
    }

    @Test func aNewTranscriptionWithoutNamesToKeepLeavesTwoEmptyLists() async throws {
        let id = try await meeting()
        try await store.save(
            Edits(transcriptCreatedAt: created).naming(camille, "Camille"), for: id, settingAside: false)
        let again = transcript(at: created.addingTimeInterval(600), timing: .none)

        try await store.saveTranscript(again, responses: [], for: id)

        #expect(await store.edits(for: id, fitting: again) == .edits(Edits(transcriptCreatedAt: again.createdAt)))
    }

    @Test func aNewTranscriptionSetsAsideEditsThatDidNotFit() async throws {
        let id = try await meeting()
        try Data("abîmé".utf8).write(to: file(MeetingStore.editsFile, of: id))
        let again = transcript(at: created.addingTimeInterval(600))

        try await store.saveTranscript(again, responses: [], for: id)

        #expect(try String(contentsOf: file("edits.old.json", of: id), encoding: .utf8) == "abîmé")
        #expect(await store.edits(for: id, fitting: again) == .edits(Edits(transcriptCreatedAt: again.createdAt)))
    }

    @Test func aFirstTranscriptionWritesNoEdits() async throws {
        let id = try await meeting()

        #expect(!FileManager.default.fileExists(atPath: file(MeetingStore.editsFile, of: id).path))
    }

    @Test func aNewTranscriptionNeverRunsOverEditsItCannotRead() async throws {
        let id = try await meeting()
        try await store.save(names(), for: id, settingAside: false)
        let edits = file(MeetingStore.editsFile, of: id)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: edits.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: edits.path) }

        await #expect(throws: (any Error).self) {
            try await store.saveTranscript(transcript(at: created.addingTimeInterval(600)), responses: [], for: id)
        }
        #expect(try await store.transcript(for: id) == transcript())
    }

    @Test func theVoiceCountFollowsJoinsWhenTheMeetingHasOne() async throws {
        let id = try await meeting()
        try await store.update(id) {
            $0.transcription = TranscriptionStatus(
                state: .done,
                result: TranscriptionResult(
                    engine: transcript().engine, timing: .segment, voices: 2, finishedAt: created, elapsed: 1))
        }
        let joined = Edits(transcriptCreatedAt: created).joining(.microphone, to: camille)

        let counted = try await store.save(joined, for: id, settingAside: false)

        #expect(counted == 1)
        #expect(try await store.meeting(id).transcription.result?.voices == 1)
        #expect(try await store.save(joined, for: id, settingAside: false) == nil)
    }

    @Test func noVoiceCountIsAddedWhereThereWasNone() async throws {
        let id = try await meeting()

        let counted = try await store.save(
            Edits(transcriptCreatedAt: created).joining(.microphone, to: camille), for: id, settingAside: false)

        #expect(counted == nil)
        #expect(try await store.meeting(id).transcription.result?.voices == nil)
    }

    @Test func aPassageGivenToAnAddedVoiceIsReadBackAndCounted() async throws {
        let id = try await meeting()
        try await store.update(id) {
            $0.transcription = TranscriptionStatus(
                state: .done,
                result: TranscriptionResult(
                    engine: transcript().engine, timing: .segment, voices: 2, finishedAt: created, elapsed: 1))
        }
        let (added, label) = Edits(transcriptCreatedAt: created).addingVoice()
        let given = added.giving([0], of: transcript(), to: label).naming(label, "Lina")

        let counted = try await store.save(given, for: id, settingAside: false)

        #expect(counted == nil)
        #expect(await store.edits(for: id, fitting: transcript()) == .edits(given))
        let json = try String(contentsOf: file(MeetingStore.editsFile, of: id), encoding: .utf8)
        #expect(json.contains(#""voice" : 1"#))
        #expect(!json.contains(#""track" : null"#))
        let both = given.giving([1], of: transcript(), to: label)
        #expect(try await store.save(both, for: id, settingAside: false) == 1)
        #expect(try await store.meeting(id).transcription.result?.voices == 1)
    }

}
