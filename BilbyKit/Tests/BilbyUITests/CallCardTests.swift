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
struct CallCardTests {
    private let folder = Scratch.folder.appending(path: "calls")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let said = OSAllocatedUnfairLock(initialState: [String]())
    private let isHeld = OSAllocatedUnfairLock(initialState: false)
    private let chunks = OSAllocatedUnfairLock(initialState: [Recording.Track: Int]())
    private let sent = OSAllocatedUnfairLock(initialState: [String]())
    private let tracks = OSAllocatedUnfairLock(initialState: Recording.Track.allCases)

    init() throws {
        let store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        self.store = store
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder), defaults: try Scratch.defaults())
        let prepareCall: CallPreparation = { [isHeld, tracks, chunks] _, _, _, folder, progress in
            while isHeld.withLock({ $0 }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            progress(1)
            return try tracks.withLock({ $0 }).map { track in
                let count = chunks.withLock { $0[track] } ?? 1
                let files = try (0..<count).map { index in
                    let file = folder.appending(path: "\(track.rawValue)-\(index + 1).m4a")
                    try Data(repeating: 0, count: 1_000_000).write(to: file)
                    return CallUpload.Chunk(file: file, range: Double(index) * 5...Double(index + 1) * 5)
                }
                return CallUpload(
                    track: track, map: TimeMap(joining: [0..<count * 500], framesPerSecond: 100), chunks: files)
            }
        }
        model = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: client, workFolder: folder.appending(path: "upload"), prepareCall: prepareCall),
            notices: try .fake(), defaults: try Scratch.defaults()
        ) { [said] text, _ in said.withLock { $0.append(text) } }
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func recorded(loading: Bool = true) async throws -> UUID {
        let recording = Recording(startedAt: .now)
        var meeting = Meeting.recorded(recording, title: "Appel")
        meeting.duration = 720
        meeting.origin.fileSize = 141_000_000
        try await store.create(meeting, recording: recording)
        try TestAudio.tonesWithSilence(at: folder.appending(path: "a.wav"), parts: [(1, true)], channels: 1)
        _ = try await AudioTranscoder.transcode(
            folder.appending(path: "a.wav"), to: store.audioURL(for: meeting.id), format: .playback)
        if loading { await model.load() }
        return meeting.id
    }

    @discardableResult
    private func addEngine(answering body: String?, limit: Int? = nil) -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        StubProtocol.register(host: host) { _ in body.map { (200, [:], Data($0.utf8)) } }
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        let engine = Engine(name: "Mini", accountID: account.id, model: "m", uploadLimit: limit)
        return engines.add(engine, account: account, key: "k", testing: false)
    }

    private func place(of engine: Engine) throws -> String {
        AudioRoute.place(of: try #require(engines.account(for: engine)))
    }

    private func answer(_ replies: [String: (status: Int, body: String)], from engine: Engine) throws {
        let host = try #require(engines.account(for: engine)?.host)
        StubProtocol.register(host: host) { [sent] request in
            let file = StubProtocol.fileName(in: request) ?? ""
            sent.withLock { $0.append(file) }
            return replies[file].map { ($0.status, [:], Data($0.body.utf8)) }
        }
    }

    private func failOneTrack(_ failing: Recording.Track, status: Int = 500, with engine: Engine) async throws -> UUID {
        let id = try await recorded()
        let replies = Recording.Track.allCases.map { track in
            ("\(track.rawValue)-1.m4a", track == failing ? (status, "") : (200, Self.answer()))
        }
        try answer(Dictionary(uniqueKeysWithValues: replies), from: engine)
        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }
        #expect(state(of: id) == .failed)
        return id
    }

    private func state(of id: UUID) -> TranscriptionStatus.State? {
        model.meeting(id)?.transcription.state
    }

    private func card(of id: UUID) throws -> StatusCard {
        try #require(model.meeting(id).flatMap { model.card(for: $0, now: .now) })
    }

    private func isUploading(_ id: UUID) -> Bool {
        if case .uploadingCall = model.jobs[id]?.step { true } else { false }
    }

    private static func answer(speaker: String? = nil) -> String {
        let label = speaker.map { #","speaker":"\#($0)""# } ?? ""
        return #"{"text":"Oui.","segments":[{"start":0,"end":1,"text":"Oui."\#(label)}]}"#
    }

    @Test func theCardFollowsBothTracks() async throws {
        let engine = addEngine(answering: nil)
        let id = try await recorded()
        let place = try place(of: engine)
        isHeld.withLock { $0 = true }

        model.transcribe([id], with: engine)
        #expect(model.jobs[id]?.step == .preparingCall(0))
        #expect(
            try card(of: id).note
                == localized(
                    "Bilby is removing the silences and the echo from your voice, then the two tracks will go to \(place)."
                ))
        isHeld.withLock { $0 = false }
        try await wait { isUploading(id) }

        let card = try card(of: id)
        #expect(card.tracks.map(\.name) == [localized("Your voice"), localized("The call")])
        #expect(card.bars.isEmpty)
        #expect(card.title == localized("Uploading to \("Mini")"))
        #expect(
            card.number
                == localized(
                    "\(Wording.megabytes(0, digits: 1...1)) of \(Wording.megabytes(2_000_000, digits: 1...1)) MB"))
        #expect(
            card.note
                == localized(
                    "The two tracks are going separately to \(place), without the silences and compressed: \("141") MB recorded, \("2") MB sent."
                ))
        let meeting = try #require(model.meeting(id))
        #expect(model.rowStatus(of: meeting) == .progress(0, localized("Upload")))
        model.cancel(id)
        #expect(model.meeting(id)?.transcription.state == TranscriptionStatus.State.none)
    }

    @Test func whileBothTracksAreTranscribedTheCardSaysSo() async throws {
        let engine = addEngine(answering: nil)
        let id = try await recorded()
        model.transcribe([id], with: engine)
        try await wait { isUploading(id) }
        let upload = { (track: Recording.Track) in TrackUpload(track: track, plan: UploadPlan(sizes: [1])) }

        model.jobs[id]?.step = .transcribingCall(since: .now, [upload(.microphone), upload(.system)])
        let length = Wording.audioLength(720)
        #expect(try card(of: id).title == localized("\("Mini") is transcribing \(length) of the call, in two tracks"))
        #expect(try card(of: id).bars == [.running])

        model.jobs[id]?.step = .transcribingCall(since: .now, [upload(.microphone)])
        #expect(try card(of: id).title == localized("\("Mini") is transcribing \(length) of audio"))
    }

    @Test(arguments: Recording.Track.allCases)
    func aTrackThatLeavesAloneIsNamed(track: Recording.Track) async throws {
        tracks.withLock { $0 = [track] }
        let engine = addEngine(answering: nil)
        let id = try await recorded()
        let place = try place(of: engine)

        model.transcribe([id], with: engine)
        try await wait { isUploading(id) }

        #expect(try card(of: id).tracks.count == 1)
        #expect(
            try card(of: id).note
                == (track == .microphone
                    ? localized("Bilby only heard your voice: it’s going to \(place), without the silences.")
                    : localized("Bilby only heard the call: it’s going to \(place), without the silences.")))
    }

    @Test func aTrackCutForTheEngineShowsItsPieces() async throws {
        let engine = addEngine(answering: nil, limit: 25_000_000)
        let id = try await recorded()
        model.transcribe([id], with: engine)
        try await wait { isUploading(id) }

        model.jobs[id]?.step = .uploadingCall([
            TrackUpload(track: .microphone, plan: UploadPlan(sizes: [4, 4])),
            TrackUpload(track: .system, plan: UploadPlan(sizes: [4])),
        ])

        #expect(try card(of: id).tracks.map(\.bars.count) == [2, 1])
        #expect(
            try card(of: id).note.hasSuffix(
                localized("\("Mini") accepts \("25") MB per upload: Bilby cut the audio at silences.")))
    }

    @Test func aRecordingWithoutAVoiceIsNotAFailureOfTheEngine() async throws {
        tracks.withLock { $0 = [] }
        let engine = addEngine(answering: nil)
        let id = try await recorded()

        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }

        let card = try card(of: id)
        #expect(card.title == localized("Nothing to transcribe"))
        #expect(card.isWarning && !card.isFailure)
        #expect(card.actions == [.showInFinder, .retry])
        let meeting = try #require(model.meeting(id))
        #expect(model.rowStatus(of: meeting) == .warning(localized("Nothing to transcribe")))
        #expect(engines.status(of: engine) == .untested)
    }

    @Test func aCallTeachesWhetherTheEngineSeparatesVoices() async throws {
        let plain = addEngine(answering: Self.answer())
        let separating = addEngine(answering: Self.answer(speaker: "speaker_1"))
        let id = try await recorded()

        model.transcribe([id], with: plain)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.transcription.result?.voices == 2)
        #expect(engines.status(of: plain).summary == localized("Ready"))
        #expect(!engines.separatesVoices(plain))

        model.transcribe([id], with: separating)
        try await wait { model.jobs.isEmpty }
        #expect(engines.separatesVoices(separating))
    }

    @Test func anEngineWithoutTimesIsRememberedAndTheCardSaysWhyTheVoicesAreTogether() async throws {
        let engine = addEngine(answering: #"{"text":"Salut. Bonjour."}"#)
        let host = try #require(engines.account(for: engine)?.host)
        let id = try await recorded()

        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }
        #expect(engines.lacksTimes(engine))
        let first = StubProtocol.requests(for: host).count
        #expect(
            try card(of: id).note.contains(localized("So Bilby can’t tell your voice from the call.")))

        model.transcribe([id], with: engine)
        #expect(model.jobs[id]?.step == .preparing(0))
        try await wait { model.jobs.isEmpty }
        #expect(StubProtocol.requests(for: host).count == first + 1)
    }

    @Test func eachStepOfACallIsAnnouncedOnce() async throws {
        let engine = addEngine(answering: Self.answer())
        let id = try await recorded()

        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }

        #expect(
            said.withLock { $0 } == [
                localized("\("Appel"): uploading to \("Mini")"), localized("\("Appel"): transcription in progress"),
                localized("\("Appel"): transcript ready"),
            ])
    }

    @Test(arguments: Recording.Track.allCases)
    func tryingAgainShowsOnlyTheTrackThatLeaves(missing: Recording.Track) async throws {
        let engine = addEngine(answering: nil)
        let id = try await failOneTrack(missing, with: engine)
        said.withLock { $0.removeAll() }
        let place = try place(of: engine)
        try answer([:], from: engine)
        isHeld.withLock { $0 = true }

        model.transcribe([id], with: engine)
        #expect(model.jobs[id]?.step == .preparing(0))
        isHeld.withLock { $0 = false }
        try await wait { isUploading(id) }

        let card = try card(of: id)
        #expect(card.tracks.map(\.name) == [missing == .microphone ? localized("Your voice") : localized("The call")])
        #expect(
            card.number
                == localized(
                    "\(Wording.megabytes(0, digits: 1...1)) of \(Wording.megabytes(1_000_000, digits: 1...1)) MB"))
        #expect(
            card.note
                == (missing == .microphone
                    ? localized("The call is already transcribed: only your voice is going to \(place).")
                    : localized("Your voice is already transcribed: only the call is going to \(place).")))
        #expect(said.withLock { $0 } == [localized("\("Appel"): uploading to \("Mini")")])
    }

    @Test func aRefusedUploadOfACallDoesNotInventItsSize() async throws {
        let engine = addEngine(answering: nil)
        let id = try await failOneTrack(.system, status: 413, with: engine)

        #expect(
            try card(of: id).note.contains(
                localized(
                    "\("Mini") refuses an upload this large. With a \("25") MB limit, Bilby cuts the audio at silences, this time and the next ones."
                )))
    }

    @Test func cancellingWhileWaitingForgetsTheAnswerAlreadyReceived() async throws {
        let engine = addEngine(answering: nil)
        let others = [try await recorded(loading: false), try await recorded(loading: false)]
        let id = try await failOneTrack(.system, with: engine)
        try answer([:], from: engine)
        model.transcribe(others, with: engine)
        try await wait { sent.withLock { $0.count } == 6 }

        model.transcribe([id], with: engine)
        #expect(model.jobs[id]?.step == .queued)
        for meeting in [id] + others { model.cancel(meeting) }
        await model.diskWorkDone(for: id)
        try answer(
            ["microphone-1.m4a": (200, Self.answer()), "system-1.m4a": (200, Self.answer())], from: engine)
        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }

        #expect(sent.withLock { $0.dropFirst(6).sorted() } == ["microphone-1.m4a", "system-1.m4a"])
    }

    @Test func deletingForgetsTheAnswerAlreadyReceived() async throws {
        let engine = addEngine(answering: nil)
        let id = try await failOneTrack(.system, with: engine)

        model.moveToTrash(id)
        model.putBack(id)
        await model.diskWorkDone(for: id)
        try answer(
            ["microphone-1.m4a": (200, Self.answer()), "system-1.m4a": (200, Self.answer())], from: engine)
        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }

        #expect(sent.withLock { $0.dropFirst(2).sorted() } == ["microphone-1.m4a", "system-1.m4a"])
    }

    @Test func aTrackInSeveralPiecesIsAnnouncedOnceWhenTryingAgain() async throws {
        let engine = addEngine(answering: nil)
        chunks.withLock { $0 = [.microphone: 2] }
        let id = try await recorded()
        let heard = (status: 200, body: Self.answer())
        try answer(["microphone-1.m4a": heard, "microphone-2.m4a": heard, "system-1.m4a": (500, "")], from: engine)
        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }
        said.withLock { $0.removeAll() }
        try answer(["system-1.m4a": heard], from: engine)

        model.transcribe([id], with: engine)
        try await wait { model.jobs.isEmpty }

        #expect(
            said.withLock { $0 } == [
                localized("\("Appel"): uploading to \("Mini")"), localized("\("Appel"): transcription in progress"),
                localized("\("Appel"): transcript ready"),
            ])
    }
}
