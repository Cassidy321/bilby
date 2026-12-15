import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyEngines

@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct CallTranscriberTests {
    private static let voice =
        #"{"text":"Salut. À vendredi.","segments":[{"start":0.5,"end":2.5,"text":"Salut.","speaker":"speaker_1"},{"start":3.5,"end":5.5,"text":"À vendredi.","speaker":"speaker_2"}]}"#
    private static let call =
        #"{"text":"Bonjour. Ça marche.","segments":[{"start":0.5,"end":2,"text":"Bonjour.","speaker":"speaker_1"},{"start":2,"end":3.5,"text":"Ça marche.","speaker":"speaker_2"}]}"#
    private static let untimed = #"{"text":"Salut. Bonjour."}"#
    private static let empty = #"{"text":"","segments":[]}"#

    private let stub = StubbedEngine()
    private let store = MeetingStore(root: Scratch.folder.appending(path: "Meetings"))
    private let phases = OSAllocatedUnfairLock(initialState: [TranscriptionPhase]())
    private let sent = OSAllocatedUnfairLock(initialState: [String]())
    private let voiceMap = TimeMap(joining: [0..<300, 2_000..<2_300], framesPerSecond: 100)
    private let callMap = TimeMap(joining: [600..<1_000], framesPerSecond: 100)

    private func recordedMeeting() async throws -> Meeting {
        let recording = Recording(startedAt: Date(timeIntervalSince1970: 1_797_244_927))
        var meeting = Meeting.recorded(recording, title: "Appel")
        meeting.duration = 23
        try await store.create(meeting, recording: recording)
        try TestAudio.tonesWithSilence(
            at: Scratch.folder.appending(path: "audio.wav"), parts: [(2, true)], channels: 1)
        _ = try await AudioTranscoder.transcode(
            Scratch.folder.appending(path: "audio.wav"), to: store.audioURL(for: meeting.id), format: .playback)
        return meeting
    }

    private func uploads(_ tracks: Recording.Track..., chunks: Int = 1) -> CallPreparation {
        let maps: [Recording.Track: TimeMap] = [.microphone: voiceMap, .system: callMap]
        return { _, _, _, folder, progress in
            progress(1)
            return try tracks.map { track in
                let map = try #require(maps[track])
                let length = map.uploadDuration / Double(chunks)
                let files = try (0..<chunks).map { index in
                    let file = folder.appending(path: "\(track.rawValue)-\(index + 1).m4a")
                    try Data(repeating: 0, count: 1_000).write(to: file)
                    return CallUpload.Chunk(file: file, range: Double(index) * length...Double(index + 1) * length)
                }
                return CallUpload(track: track, map: map, chunks: files)
            }
        }
    }

    private enum Reply {
        case text(String)
        case refusal(Int)
        case silence
    }

    private func answer(_ replies: [String: Reply]) {
        StubProtocol.register(host: stub.host) { [sent] request in
            let file = StubProtocol.fileName(in: request) ?? ""
            sent.withLock { $0.append(file) }
            return switch replies[file] {
            case .text(let body): (200, [:], Data(body.utf8))
            case .refusal(let status): (status, [:], Data())
            case .silence: nil
            case nil: (500, [:], Data())
            }
        }
    }

    private func sentFiles() -> [String] {
        sent.withLock { $0.sorted() }
    }

    private func transcriber(_ prepare: @escaping CallPreparation) -> Transcriber {
        Transcriber(
            store: store, client: stub.client, workFolder: Scratch.folder.appending(path: "upload"),
            prepareCall: prepare)
    }

    private func transcribe(
        _ meeting: Meeting, _ prepare: @escaping CallPreparation, lacksTimes: Bool = false
    ) async throws -> Meeting {
        try await transcriber(prepare).transcribe(meeting, with: stub.endpoint(), lacksTimes: lacksTimes) { phase in
            phases.withLock { $0.append(phase) }
        }
    }

    private func texts(of meeting: Meeting) async throws -> [String] {
        try #require(try await store.transcript(for: meeting.id)).segments.map(\.text)
    }

    @Test func theTwoTracksLeaveTogether() async throws {
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .text(Self.call)])
        StubProtocol.hold(host: stub.host)
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        let endpoint = stub.endpoint()

        let task = Task { try await transcriber.transcribe(meeting, with: endpoint) }
        while StubProtocol.requests(for: stub.host).count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(try await store.transcript(for: meeting.id) == nil)
        StubProtocol.release(host: stub.host)
        let done = try await task.value
        #expect(sentFiles() == ["microphone-1.m4a", "system-1.m4a"])
        #expect(done.transcription.state == .done)
        #expect(try await texts(of: meeting) == ["Salut.", "Bonjour.", "Ça marche.", "À vendredi."])
        let result = try #require(done.transcription.result)
        #expect(result.voices == 3)
        #expect(result.timing == .segment)
    }

    @Test func eachAnswerIsKeptWithItsTrackAndTimes() async throws {
        answer([
            "microphone-1.m4a": .text(Self.voice), "microphone-2.m4a": .text(Self.empty),
            "system-1.m4a": .text(Self.call), "system-2.m4a": .text(Self.call),
        ])
        let meeting = try await recordedMeeting()

        let done = try await transcribe(meeting, uploads(.microphone, .system, chunks: 2))

        let responses = try await store.engineResponses(for: meeting.id)
        #expect(responses.map(\.track) == [.microphone, .microphone, .system, .system])
        #expect(responses.map(\.offset) == [0, 3, 0, 2])
        #expect(responses.map(\.map) == [voiceMap, voiceMap, callMap, callMap])
        #expect(done.transcription.result?.voices == nil)
        let speakers = try #require(try await store.transcript(for: meeting.id)).segments
            .filter { $0.track == .system }.compactMap(\.speaker)
        #expect(Set(speakers) == ["1:speaker_1", "1:speaker_2", "2:speaker_1", "2:speaker_2"])
    }

    @Test func aSilentTrackIsNotSent() async throws {
        answer(["microphone-1.m4a": .text(Self.voice)])
        let meeting = try await recordedMeeting()

        let done = try await transcribe(meeting, uploads(.microphone))

        #expect(sentFiles() == ["microphone-1.m4a"])
        #expect(done.transcription.result?.voices == 1)
        #expect(try await texts(of: meeting) == ["Salut.", "À vendredi."])
    }

    @Test func anEmptyAnswerForOneTrackIsNotAFailure() async throws {
        answer(["microphone-1.m4a": .text(Self.empty), "system-1.m4a": .text(Self.call)])
        let meeting = try await recordedMeeting()

        let done = try await transcribe(meeting, uploads(.microphone, .system))

        #expect(try await texts(of: meeting) == ["Bonjour.", "Ça marche."])
        #expect(done.transcription.result?.voices == 2)
        #expect(done.transcription.result?.timing == .segment)
    }

    @Test func nothingSaidIsNamedAsSuch() async throws {
        answer(["microphone-1.m4a": .text(Self.empty), "system-1.m4a": .text(Self.empty)])
        let meeting = try await recordedMeeting()

        await #expect(throws: TranscriberError.nothingSaid(meeting.id)) {
            _ = try await transcribe(meeting, uploads(.microphone, .system))
        }
        #expect(sentFiles().count == 2)
        #expect(try await store.meeting(meeting.id).transcription.error == .noSpeech)

        await #expect(throws: TranscriberError.nothingSaid(meeting.id)) {
            _ = try await transcribe(meeting, uploads())
        }
        #expect(sentFiles().count == 2)
    }

    @Test func tryingAgainAfterTwoEmptyAnswersAsksTheEngineAgain() async throws {
        answer(["microphone-1.m4a": .text(Self.empty), "system-1.m4a": .text(Self.empty)])
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        let endpoint = stub.endpoint()
        await #expect(throws: TranscriberError.nothingSaid(meeting.id)) {
            _ = try await transcriber.transcribe(meeting, with: endpoint)
        }

        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .text(Self.call)])
        _ = try await transcriber.transcribe(meeting, with: endpoint)

        #expect(try await texts(of: meeting).count == 4)
    }

    @Test func anAnswerThatIsNotATranscriptStillFails() async throws {
        answer(["microphone-1.m4a": .text(#"{"status":"ok"}"#), "system-1.m4a": .text(Self.call)])
        let meeting = try await recordedMeeting()

        await #expect(throws: EngineError.self) {
            _ = try await transcribe(meeting, uploads(.microphone, .system))
        }

        #expect(try await store.meeting(meeting.id).transcription.error == .unreadable)
    }

    private func expectFailure(
        _ failure: TranscriptionFailure, of meeting: Meeting, by transcriber: Transcriber, with endpoint: Endpoint
    ) async throws {
        await #expect(throws: EngineError.self) {
            _ = try await transcriber.transcribe(meeting, with: endpoint)
        }
        #expect(try await store.meeting(meeting.id).transcription.error == failure)
        #expect(try await store.transcript(for: meeting.id) == nil)
    }

    @Test func tryingAgainSendsOnlyTheTrackThatFailed() async throws {
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .refusal(500)])
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        let endpoint = stub.endpoint()
        try await expectFailure(.server, of: meeting, by: transcriber, with: endpoint)
        #expect(sentFiles() == ["microphone-1.m4a", "system-1.m4a"])

        answer(["system-1.m4a": .text(Self.call)])
        let done = try await transcriber.transcribe(meeting, with: endpoint) { phase in
            phases.withLock { $0.append(phase) }
        }

        #expect(sentFiles() == ["microphone-1.m4a", "system-1.m4a", "system-1.m4a"])
        #expect(try await texts(of: meeting) == ["Salut.", "Bonjour.", "Ça marche.", "À vendredi."])
        #expect(try await store.engineResponses(for: meeting.id).map(\.track) == [.microphone, .system])
        #expect(done.transcription.result?.voices == 3)
        let first = phases.withLock { $0 }.lazy.compactMap { phase in
            if case .uploadingCall(let tracks) = phase { tracks } else { nil }
        }.first
        #expect(first?.map(\.sent) == [1_000, 0])
        #expect(first?.map(\.isSending) == [false, true])
        #expect(first?.map(\.isReceived) == [true, false])
        #expect(phases.withLock { $0.first } == .preparing(1))

        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .text(Self.call)])
        _ = try await transcriber.transcribe(done, with: endpoint)
        #expect(sentFiles().count == 5)
    }

    @Test func changingTheModelSendsBothAgain() async throws {
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .refusal(500)])
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        try await expectFailure(.server, of: meeting, by: transcriber, with: stub.endpoint())

        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .text(Self.call)])
        _ = try await transcriber.transcribe(meeting, with: stub.endpoint(model: "another"))

        #expect(sentFiles().count == 4)
    }

    @Test func aNewKeyKeepsTheAnswerAlreadyReceived() async throws {
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .refusal(401)])
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        try await expectFailure(.unauthorized, of: meeting, by: transcriber, with: stub.endpoint(key: "old"))

        answer(["system-1.m4a": .text(Self.call)])
        _ = try await transcriber.transcribe(meeting, with: stub.endpoint(uploadLimit: 25_000_000, key: "new"))

        #expect(sentFiles().count == 3)
        #expect(try await texts(of: meeting).count == 4)
    }

    @Test(arguments: [(500, 413, TranscriptionFailure.tooLarge), (500, 401, .unauthorized), (429, 500, .rateLimited)])
    func whenBothTracksFailTheErrorThatCanBeFixedIsShown(
        voice: Int, call: Int, shown: TranscriptionFailure
    ) async throws {
        answer(["microphone-1.m4a": .refusal(voice), "system-1.m4a": .refusal(call)])
        let meeting = try await recordedMeeting()

        try await expectFailure(
            shown, of: meeting, by: transcriber(uploads(.microphone, .system)), with: stub.endpoint())

        #expect(sentFiles().count == 2)
    }

    @Test(arguments: [true, false])
    func cancellingOrDeletingForgetsTheAnswerAlreadyReceived(byCancelling: Bool) async throws {
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .refusal(500)])
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        let endpoint = stub.endpoint()
        try await expectFailure(.server, of: meeting, by: transcriber, with: endpoint)

        if byCancelling {
            answer(["system-1.m4a": .silence])
            let task = Task { try await transcriber.transcribe(meeting, with: endpoint) }
            while sentFiles().count < 3 { try await Task.sleep(for: .milliseconds(5)) }
            task.cancel()
            await #expect(throws: CancellationError.self) { _ = try await task.value }
        } else {
            transcriber.forgetAnswers(for: meeting.id)
        }
        let before = sentFiles().count
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .text(Self.call)])
        _ = try await transcriber.transcribe(meeting, with: endpoint)

        #expect(sentFiles().count == before + 2)
    }

    @Test func anEngineWithoutTimesGetsTheMixedAudio() async throws {
        answer(["chunk-1.m4a": .text(Self.untimed)])
        let meeting = try await recordedMeeting()

        let done = try await transcribe(meeting, uploads(.microphone, .system), lacksTimes: true)

        #expect(sentFiles() == ["chunk-1.m4a"])
        #expect(done.transcription.result?.timing == Timing.none)
        #expect(done.transcription.result?.voices == nil)
        let transcript = try #require(try await store.transcript(for: meeting.id))
        #expect(transcript.segments.map(\.track) == [nil])
        #expect(try await store.engineResponses(for: meeting.id).map(\.track) == [nil])
    }

    @Test func anEngineFoundWithoutTimesGetsTheMixedAudioOnce() async throws {
        answer([
            "microphone-1.m4a": .silence, "system-1.m4a": .text(Self.untimed), "chunk-1.m4a": .text(Self.untimed),
        ])
        StubProtocol.hold(host: stub.host)
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        let endpoint = stub.endpoint()

        let task = Task {
            try await transcriber.transcribe(meeting, with: endpoint) { phase in phases.withLock { $0.append(phase) } }
        }
        while StubProtocol.requests(for: stub.host).count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        StubProtocol.release(host: stub.host)
        let done = try await task.value

        #expect(StubProtocol.requests(for: stub.host).count == 3)
        #expect(sentFiles().filter { $0 == "chunk-1.m4a" }.count == 1)
        #expect(done.transcription.result?.timing == Timing.none)
        #expect(phases.withLock { $0.contains(.answered(timing: .none, speakers: false)) })
    }

    @Test func passagesWithoutAnyTextAreAnAnswerWithoutTimes() async throws {
        answer([
            "microphone-1.m4a": .text(#"{"text":"Salut.","segments":[{"start":0,"end":3}]}"#),
            "chunk-1.m4a": .text(Self.untimed),
        ])
        let meeting = try await recordedMeeting()

        _ = try await transcribe(meeting, uploads(.microphone))

        #expect(try await texts(of: meeting) == ["Salut. Bonjour."])
    }

    @Test func aSilentPartOfTheMixDoesNotEraseTheTimingOfTheOthers() async throws {
        answer(["chunk-1.m4a": .text(Self.empty), "chunk-2.m4a": .text(Self.call)])
        let meeting = try await recordedMeeting()

        let done = try await transcriber(uploads()).transcribe(
            meeting, with: stub.endpoint(uploadLimit: 6_000), lacksTimes: true)

        #expect(sentFiles() == ["chunk-1.m4a", "chunk-2.m4a"])
        #expect(done.transcription.result?.timing == .segment)
    }

    @Test func anAnswerWithNeitherTextNorPassagesIsSilence() async throws {
        answer(["microphone-1.m4a": .text(#"{"text":null,"segments":[]}"#), "system-1.m4a": .text(Self.call)])
        let meeting = try await recordedMeeting()

        _ = try await transcribe(meeting, uploads(.microphone, .system))

        #expect(try await texts(of: meeting) == ["Bonjour.", "Ça marche."])
    }

    @Test func aSilentCallSentInOnePieceIsNamedAsSuch() async throws {
        answer(["chunk-1.m4a": .text(#"{"text":""}"#)])
        let meeting = try await recordedMeeting()

        await #expect(throws: TranscriberError.nothingSaid(meeting.id)) {
            _ = try await transcribe(meeting, uploads(.microphone), lacksTimes: true)
        }
    }

    @Test func cancellingStopsBothUploads() async throws {
        answer(["microphone-1.m4a": .silence, "system-1.m4a": .silence])
        let meeting = try await recordedMeeting()
        let transcriber = transcriber(uploads(.microphone, .system))
        let endpoint = stub.endpoint()

        let task = Task { try await transcriber.transcribe(meeting, with: endpoint) }
        while StubProtocol.requests(for: stub.host).count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        while StubProtocol.stops(for: stub.host) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await store.meeting(meeting.id).transcription.state == .none)
    }

    @Test func eachTrackReportsItsOwnProgress() async throws {
        answer(["microphone-1.m4a": .text(Self.voice), "system-1.m4a": .text(Self.call)])
        let meeting = try await recordedMeeting()

        _ = try await transcribe(meeting, uploads(.microphone, .system))

        let shown = phases.withLock { $0 }
        #expect(shown.first == .preparingCall(1))
        #expect(shown.last == .answered(timing: .segment, speakers: true))
        let first = shown.lazy.compactMap { phase in
            if case .uploadingCall(let tracks) = phase { tracks } else { nil }
        }.first
        #expect(first?.map(\.track) == [.microphone, .system])
        #expect(first?.allSatisfy { $0.sent == 0 && $0.plan.sizes == [1_000] } == true)
        let last = shown.compactMap { phase in
            if case .transcribingCall(let tracks) = phase { tracks } else { nil }
        }
        #expect(last.count == 1)
        #expect(last.first?.allSatisfy { $0.sent == 1_000 && !$0.isSending } == true)
    }

    @Test func anImportedFileStillLeavesInOneUpload() async throws {
        answer(["chunk-1.m4a": .text(Self.call)])
        let source = TestAudio.temporaryURL("point.wav")
        try TestAudio.tonesWithSilence(at: source, parts: [(2, true)])
        let meeting = try await MeetingImporter(store: store).importAudio(
            from: source, into: MeetingImporter.meeting(for: source))

        let done = try await transcribe(meeting, uploads(.microphone, .system))

        #expect(sentFiles() == ["chunk-1.m4a"])
        #expect(done.transcription.result?.voices == 2)
        #expect(try await store.engineResponses(for: meeting.id).allSatisfy { $0.track == nil && $0.map == nil })
    }

    @Test func anImportWithAnEmptyAnswerIsStillUnreadable() async throws {
        answer(["chunk-1.m4a": .text(Self.empty)])
        let source = TestAudio.temporaryURL("point.wav")
        try TestAudio.tonesWithSilence(at: source, parts: [(2, true)])
        let meeting = try await MeetingImporter(store: store).importAudio(
            from: source, into: MeetingImporter.meeting(for: source))

        await #expect(throws: EngineError.self) { _ = try await transcribe(meeting, uploads()) }

        #expect(try await store.meeting(meeting.id).transcription.error == .unreadable)
    }
}
