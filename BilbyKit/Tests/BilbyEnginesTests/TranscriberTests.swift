import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyEngines

@Suite(.serialized, .timeLimit(.minutes(1)))
struct TranscriberTests {
    private let stub = StubbedEngine()
    private let root = FileManager.default.temporaryDirectory.appending(path: "bilby-pipeline-\(UUID().uuidString)")

    private func importedMeeting(_ store: MeetingStore, parts: [(seconds: Double, loud: Bool)]) async throws -> Meeting
    {
        let source = TestAudio.temporaryURL("point.wav")
        try TestAudio.tonesWithSilence(at: source, parts: parts)
        let importer = MeetingImporter(store: store)
        return try await importer.importAudio(from: source, into: try await importer.makeMeeting(for: source))
    }

    private func transcriber(_ store: MeetingStore) -> Transcriber {
        Transcriber(store: store, client: stub.client)
    }

    @Test func transcribesAndStoresTheResult() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(3, true)])
        let endpoint = stub.endpoint()
        let phases = OSAllocatedUnfairLock(initialState: [TranscriptionPhase]())

        let transcript = try await transcriber(store).transcribe(meeting, with: endpoint) { phase in
            phases.withLock { $0.append(phase) }
        }

        #expect(transcript.timing == .segment)
        #expect(transcript.engine.name == "Test engine")
        #expect(try await store.transcript(for: meeting.id) == transcript)
        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription == TranscriptionStatus(state: .done, engineID: endpoint.engine.id))
        #expect(try await store.engineResponses(for: meeting.id).map(\.offset) == [0])
        #expect(phases.withLock { $0.contains(.preparing(1)) })
        #expect(phases.withLock { $0.contains(.uploading(sent: 0, total: 0, chunk: 1, chunks: 1)) })
    }

    @Test func splitsOnSilenceWhenTheEngineHasALimit() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(6, true), (1, false), (6, true)])
        let expectedSize = Int(13 * Double(AudioFormat.upload.bitRate) / 8)

        let transcript = try await transcriber(store).transcribe(
            meeting, with: stub.endpoint(uploadLimit: expectedSize * 8 / 10))

        #expect(StubProtocol.requests(for: stub.host).count == 2)
        let second = try #require(transcript.segments.first { $0.speaker?.hasPrefix("2:") == true })
        #expect(try #require(second.start) > 6 && second.start ?? 0 < 7.5)
        #expect(transcript.segments.first?.speaker == "1:speaker_1")
        #expect(try await store.engineResponses(for: meeting.id).count == 2)
    }

    @Test func aRefusedKeyMarksTheMeetingFailed() async throws {
        StubProtocol.respond(host: stub.host, status: 401, fixture: "mistral-401")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])

        await #expect(throws: EngineError.self) {
            _ = try await transcriber(store).transcribe(meeting, with: stub.endpoint(key: "wrong"))
        }

        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .failed)
        #expect(stored.transcription.error == .unauthorized)
        #expect(try await store.transcript(for: meeting.id) == nil)
    }

    @Test func missingAudioIsALocalFailureNotAnUntranscribedMeeting() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        try FileManager.default.removeItem(at: store.audioURL(for: meeting.id))

        await #expect(throws: (any Error).self) {
            _ = try await transcriber(store).transcribe(meeting, with: stub.endpoint())
        }

        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .failed)
        #expect(stored.transcription.error == .local)
    }

    @Test func aSecondTranscriptionOfTheSameMeetingIsRefused() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(300, true)])
        let transcriber = transcriber(store)
        let endpoint = stub.endpoint()

        let first = Task { try await transcriber.transcribe(meeting, with: endpoint) }
        while try await store.meetings().first?.transcription.state != .running {
            try await Task.sleep(for: .milliseconds(5))
        }
        await #expect(throws: TranscriberError.alreadyRunning(meeting.id)) {
            _ = try await transcriber.transcribe(meeting, with: endpoint)
        }

        let transcript = try await first.value
        #expect(try await store.transcript(for: meeting.id) == transcript)
        #expect(StubProtocol.requests(for: stub.host).count == 1)
        #expect(try await store.meetings().first?.transcription.state == .done)
    }

    @Test func cancellingLeavesTheMeetingUntranscribed() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(120, true)])
        let transcriber = transcriber(store)
        let endpoint = stub.endpoint()

        let task = Task { try await transcriber.transcribe(meeting, with: endpoint) }
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .none)
    }
}
