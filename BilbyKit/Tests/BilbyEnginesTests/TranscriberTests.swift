import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyEngines

@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct TranscriberTests {
    private let stub = StubbedEngine()
    private let root = Scratch.folder.appending(path: "pipeline")

    private func importedMeeting(_ store: MeetingStore, parts: [(seconds: Double, loud: Bool)]) async throws -> Meeting
    {
        let source = TestAudio.temporaryURL("point.wav")
        try TestAudio.tonesWithSilence(at: source, parts: parts)
        let importer = MeetingImporter(store: store)
        return try await importer.importAudio(from: source, into: MeetingImporter.meeting(for: source))
    }

    private func transcriber(_ store: MeetingStore) -> Transcriber {
        Transcriber(
            store: store, client: stub.client, workFolder: root.appending(path: "upload", directoryHint: .isDirectory))
    }

    @Test func transcribesAndStoresTheResult() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(3, true)])
        let endpoint = stub.endpoint()
        let phases = OSAllocatedUnfairLock(initialState: [TranscriptionPhase]())

        let done = try await transcriber(store).transcribe(meeting, with: endpoint) { phase in
            phases.withLock { $0.append(phase) }
        }

        let transcript = try #require(try await store.transcript(for: meeting.id))
        #expect(transcript.timing == .segment)
        #expect(transcript.engine.name == "Test engine")
        #expect(try await store.meetings() == [done])
        #expect(done.transcription.state == .done)
        #expect(done.transcription.engineID == endpoint.engine.id)
        let result = try #require(done.transcription.result)
        #expect(result.engine == transcript.engine)
        #expect(result.timing == .segment)
        #expect(result.voices == 2)
        #expect(result.elapsed > 0 && result.elapsed < 30)
        #expect(try await store.engineResponses(for: meeting.id).map(\.offset) == [0])
        #expect(phases.withLock { $0.contains(.preparing(1)) })
        let uploads = phases.withLock { phases in
            phases.compactMap { phase in if case .uploading(_, _, let plan) = phase { plan } else { nil } }
        }
        #expect(uploads.first?.chunks == 1)
        #expect(uploads.first?.total ?? 0 > 0)
    }

    @Test func splitsOnSilenceWhenTheEngineHasALimit() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(6, true), (1, false), (6, true)])
        let expectedSize = Int(13 * Double(AudioFormat.upload.bitRate) / 8)

        let phases = OSAllocatedUnfairLock(initialState: [TranscriptionPhase]())

        let done = try await transcriber(store).transcribe(
            meeting, with: stub.endpoint(uploadLimit: expectedSize * 8 / 10)
        ) { phase in phases.withLock { $0.append(phase) } }

        let transcript = try #require(try await store.transcript(for: meeting.id))
        #expect(done.transcription.result?.voices == nil)
        let lastUpload = phases.withLock { phases in
            phases.compactMap { phase in
                if case .uploading(let sent, let chunk, let plan) = phase { (sent, chunk, plan) } else { nil }
            }.last
        }
        let (sent, chunk, plan) = try #require(lastUpload)
        #expect(chunk == 2)
        #expect(sent == plan.sizes[0])
        #expect(try #require(plan.cuts.first) > 6 && plan.cuts[0] < 7.5)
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
        #expect(stored.transcription.httpStatus == 401)
        let file = try String(contentsOf: store.url(of: MeetingStore.meetingFile, for: meeting.id), encoding: .utf8)
        #expect(!file.contains("Invalid API Key"))
        #expect(try await store.transcript(for: meeting.id) == nil)
    }

    @Test func missingAudioIsNamedAsSuchNotAsAnUntranscribedMeeting() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        try FileManager.default.removeItem(at: store.audioURL(for: meeting.id))

        await #expect(throws: (any Error).self) {
            _ = try await transcriber(store).transcribe(meeting, with: stub.endpoint())
        }

        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .failed)
        #expect(stored.transcription.error == .audioUnreadable)
        #expect(StubProtocol.requests(for: stub.host).isEmpty)
    }

    @Test func aSecondTranscriptionOfTheSameMeetingIsRefused() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(3, true)])
        StubProtocol.hold(host: stub.host)
        let transcriber = transcriber(store)
        let endpoint = stub.endpoint()

        let first = Task { try await transcriber.transcribe(meeting, with: endpoint) }
        while try await store.meetings().first?.transcription.state != .running {
            try await Task.sleep(for: .milliseconds(5))
        }
        await #expect(throws: TranscriberError.alreadyRunning(meeting.id)) {
            _ = try await transcriber.transcribe(meeting, with: endpoint)
        }

        StubProtocol.release(host: stub.host)
        _ = try await first.value
        #expect(try await store.transcript(for: meeting.id) != nil)
        #expect(StubProtocol.requests(for: stub.host).count == 1)
        #expect(try await store.meetings().first?.transcription.state == .done)
    }

    @Test func cancellingLeavesTheMeetingUntranscribed() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(7, true)])
        let transcriber = transcriber(store)
        let endpoint = stub.endpoint()

        let task = Task {
            try await transcriber.transcribe(meeting, with: endpoint) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .none)
    }

    @Test func aMeetingCanBeTranscribedAgainAsSoonAsTheLastTryEnds() async throws {
        StubProtocol.respond(host: stub.host, status: 401, fixture: "mistral-401")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(1, true)])
        let transcriber = transcriber(store)

        for _ in 0..<10 {
            await #expect(throws: EngineError.self) {
                _ = try await transcriber.transcribe(meeting, with: stub.endpoint())
            }
        }
    }

    private func fileData(_ file: String, of meeting: Meeting, in store: MeetingStore) throws -> Data {
        try Data(contentsOf: store.url(of: file, for: meeting.id))
    }

    @Test func aFailedRetranscriptionKeepsTheTranscriptItWouldReplace() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        let first = try await transcriber(store).transcribe(meeting, with: stub.endpoint())
        let transcript = try fileData(MeetingStore.transcriptFile, of: meeting, in: store)
        let raw = try fileData(MeetingStore.rawTranscriptFile, of: meeting, in: store)

        StubProtocol.register(host: stub.host) { _ in (500, [:], Data("busy".utf8)) }
        await #expect(throws: EngineError.self) {
            _ = try await transcriber(store).transcribe(first, with: stub.endpoint())
        }

        #expect(try fileData(MeetingStore.transcriptFile, of: meeting, in: store) == transcript)
        #expect(try fileData(MeetingStore.rawTranscriptFile, of: meeting, in: store) == raw)
        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .failed)
        #expect(stored.transcription.error == .server)
        #expect(stored.transcription.result == first.transcription.result)
    }

    @Test func aRetranscriptionKeepsTheTranscriptUntilItEndsThenACancelLeavesItDone() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        let transcriber = transcriber(store)
        let first = try await transcriber.transcribe(meeting, with: stub.endpoint())
        let transcript = try fileData(MeetingStore.transcriptFile, of: meeting, in: store)

        StubProtocol.register(host: stub.host) { _ in nil }
        let endpoint = stub.endpoint()
        let second = Task { try await transcriber.transcribe(first, with: endpoint) }
        while StubProtocol.requests(for: stub.host).count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let running = try #require(try await store.meetings().first)
        #expect(running.transcription.state == .running)
        #expect(running.transcription.result == first.transcription.result)
        #expect(try fileData(MeetingStore.transcriptFile, of: meeting, in: store) == transcript)

        second.cancel()
        await #expect(throws: CancellationError.self) { _ = try await second.value }

        #expect(try fileData(MeetingStore.transcriptFile, of: meeting, in: store) == transcript)
        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .done)
        #expect(stored.transcription.result == first.transcription.result)
    }

    @Test func aCancelOnceTheTranscriptIsBeingSavedIsRefusedAndTheNewTextIsKept() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        let transcriber = transcriber(store)
        let first = try await transcriber.transcribe(meeting, with: stub.endpoint())
        StubProtocol.respond(host: stub.host, fixture: "groq-verbose")
        let refused = OSAllocatedUnfairLock(initialState: [Bool]())

        let second = try await transcriber.transcribe(first, with: stub.endpoint(model: "whisper-large-v3")) {
            phase in
            if phase == .saving { refused.withLock { $0.append(!transcriber.cancel(meeting.id)) } }
        }

        #expect(refused.withLock { $0 } == [true])
        #expect(second.transcription.state == .done)
        #expect(try await store.transcript(for: meeting.id)?.engine.model == "whisper-large-v3")
    }

    @Test func aCancelBeforeTheSaveKeepsTheTranscriptEvenIfTheTaskGoesOn() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        let transcriber = transcriber(store)
        let first = try await transcriber.transcribe(meeting, with: stub.endpoint())
        let transcript = try fileData(MeetingStore.transcriptFile, of: meeting, in: store)
        StubProtocol.respond(host: stub.host, fixture: "groq-verbose")
        let accepted = OSAllocatedUnfairLock(initialState: [Bool]())

        await #expect(throws: CancellationError.self) {
            _ = try await transcriber.transcribe(first, with: stub.endpoint(model: "whisper-large-v3")) { phase in
                guard case .uploading = phase, accepted.withLock({ $0.isEmpty }) else { return }
                accepted.withLock { $0.append(transcriber.cancel(meeting.id)) }
            }
        }

        #expect(accepted.withLock { $0 } == [true])
        #expect(try fileData(MeetingStore.transcriptFile, of: meeting, in: store) == transcript)
        let stored = try #require(try await store.meetings().first)
        #expect(stored.transcription.state == .done)
        #expect(stored.transcription.result == first.transcription.result)
    }

    @Test func aSuccessfulRetranscriptionReplacesTheTranscriptAndItsResult() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")
        let store = MeetingStore(root: root)
        let meeting = try await importedMeeting(store, parts: [(2, true)])
        let first = try await transcriber(store).transcribe(meeting, with: stub.endpoint())

        StubProtocol.respond(host: stub.host, fixture: "groq-verbose")
        let second = try await transcriber(store).transcribe(first, with: stub.endpoint(model: "whisper-large-v3"))

        let transcript = try #require(try await store.transcript(for: meeting.id))
        #expect(transcript.engine.model == "whisper-large-v3")
        #expect(transcript.timing == .word)
        #expect(second.transcription.result?.timing == .word)
        #expect(second.transcription.result?.engine.model == "whisper-large-v3")
        #expect(try await store.engineResponses(for: meeting.id).count == 1)
    }

    @Test func leftoversOfAnUploadAreRemoved() async throws {
        let store = MeetingStore(root: root)
        let work = root.appending(path: "upload", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: work.appending(path: "chunk-1.m4a"))

        await Transcriber(store: store, client: stub.client, workFolder: work).removeLeftovers()

        #expect(!FileManager.default.fileExists(atPath: work.path))
    }
}
