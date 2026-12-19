import BilbyCore
import BilbyEngines
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyStorage
@testable import BilbyUI

private final class Assemblies: Sendable {
    private struct State {
        var isHeld = false
        var started: [UUID] = []
        var failure: (any Error)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var started: [UUID] { state.withLock { $0.started } }

    func hold() { state.withLock { $0.isHeld = true } }

    func release() { state.withLock { $0.isHeld = false } }

    func fail(with error: (any Error)?) { state.withLock { $0.failure = error } }

    func assembly(in store: MeetingStore) -> RecordingAssembly {
        { id, progress in
            self.state.withLock { $0.started.append(id) }
            progress(0.5)
            while self.state.withLock({ $0.isHeld }), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            if let failure = self.state.withLock({ $0.failure }) { throw failure }
            return try await RecordingAssembler(store: store).assemble(id, progress: progress)
        }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct RecordingJobsTests {
    nonisolated private static let answer = #"{"text":"Oui.","segments":[{"start":0,"end":1,"text":"Oui."}]}"#
    private static let assembled = ["audio.m4a", "meeting.json", "microphone.m4a", "recording.json", "system.m4a"]
    private static let recorded = ["meeting.json", "microphone-1.caf", "recording.json", "system-1.caf"]

    private let folder = Scratch.folder.appending(path: "recordings")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let center = FakeNoticeCenter()
    private let assemblies = Assemblies()
    private let isPreparationHeld = OSAllocatedUnfairLock(initialState: false)
    private let said = OSAllocatedUnfairLock(initialState: [String]())

    init() throws {
        let store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        self.store = store
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder), defaults: try Scratch.defaults())
        let prepareCall: CallPreparation = { [isPreparationHeld] id, store, _, folder, progress in
            progress(0.5)
            while isPreparationHeld.withLock({ $0 }), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return try Recording.Track.allCases.map { track in
                let file = folder.appending(path: "\(track.rawValue)-1.m4a")
                try FileManager.default.copyItem(at: store.url(of: track, for: id), to: file)
                return CallUpload(
                    track: track, map: TimeMap(joining: [0..<200], framesPerSecond: 100),
                    chunks: [CallUpload.Chunk(file: file, range: 0...2)])
            }
        }
        model = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: client, workFolder: folder.appending(path: "upload"), prepareCall: prepareCall),
            assemble: assemblies.assembly(in: store), notices: try .fake(center), defaults: try Scratch.defaults()
        ) { [said] text, _ in said.withLock { $0.append(text) } }
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func load() async {
        if !engines.isLoaded { await engines.load() }
        await model.load()
    }

    private func record(
        stopped: Bool = true, seconds: Double = 2, callIsSilent: Bool = false
    ) async throws -> Meeting {
        let recording = Recording(startedAt: .now)
        let meeting = Meeting.recorded(recording, title: "Appel")
        try await store.create(meeting, recording: recording)
        for track in Recording.Track.allCases {
            let segment = try await store.updateRecording(meeting.id) { try $0.openSegment(track, at: 0) }
            let file = store.url(of: segment, for: meeting.id)
            guard seconds > 0 else {
                try Data(count: TrackSegment.headerSize).write(to: file)
                continue
            }
            let isLoud = track == .microphone || !callIsSilent
            try TestAudio.tonesWithSilence(at: file, parts: [(seconds, isLoud)], channels: 1)
        }
        if stopped { try await store.updateRecording(meeting.id) { $0.stop(.user, at: seconds) } }
        return meeting
    }

    @discardableResult
    private func addEngine() async -> Engine {
        if !engines.isLoaded { await engines.load() }
        let host = "\(UUID().uuidString.lowercased()).test"
        StubProtocol.register(host: host) { _ in (200, [:], Data(Self.answer.utf8)) }
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        return engines.add(
            Engine(name: "Mini", accountID: account.id, model: "m"), account: account, key: "k", testing: false)
    }

    private func requests(to engine: Engine) throws -> Int {
        StubProtocol.requests(for: try #require(engines.account(for: engine)).host).count
    }

    private func files(of id: UUID) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.folder(for: id).path).sorted()
    }

    private func card(of id: UUID) throws -> StatusCard {
        try #require(model.meeting(id).flatMap { model.card(for: $0, now: .now) })
    }

    private func place(of engine: Engine) throws -> String {
        AudioRoute.place(of: try #require(engines.account(for: engine)))
    }

    private func isHalfAssembled(_ id: UUID) -> Bool { model.jobs[id]?.step == .assembling(0.5) }

    @Test func aFinishedRecordingIsAssembledThenTranscribed() async throws {
        let engine = await addEngine()
        await load()
        var meeting = try await record()
        meeting.duration = 754
        assemblies.hold()
        isPreparationHeld.withLock { $0 = true }

        model.finish(meeting, with: engine.id)

        #expect(model.meetings.map(\.id) == [meeting.id])
        #expect(model.selectedID == meeting.id)
        let listed = try #require(model.meeting(meeting.id))
        #expect(model.facts(of: listed).last == Wording.audioLength(754))
        try await wait { isHalfAssembled(meeting.id) }
        #expect(try await store.meeting(meeting.id).duration == 0)
        #expect(try card(of: meeting.id).title == localized("Preparing the upload"))
        #expect(try card(of: meeting.id).share == 0.3)
        #expect(try card(of: meeting.id).action == .cancel)

        assemblies.release()
        try await wait { model.jobs[meeting.id]?.step == .preparingCall(0.5) }
        #expect(try card(of: meeting.id).title == localized("Preparing the upload"))
        #expect(try card(of: meeting.id).share == 0.8)

        isPreparationHeld.withLock { $0 = false }
        try await wait { model.jobs.isEmpty }
        let done = try #require(model.meeting(meeting.id))
        #expect(done.transcription.state == .done)
        #expect(abs(done.duration - 2) < 0.01)
        #expect((done.origin.fileSize ?? 0) > 0)
        #expect(done == (try await store.meeting(meeting.id)))
        #expect(model.facts(of: done).contains(Wording.audioLength(2)))
        #expect(try files(of: meeting.id) == (Self.assembled + ["transcript.json", "transcript.raw.json"]).sorted())
    }

    @Test func aRecordingCutByACrashSaysWhenItStopped() async throws {
        let meeting = try await record(stopped: false)
        await load()
        try await wait { model.jobs.isEmpty }

        let found = try #require(model.meeting(meeting.id))
        #expect(found.transcription.state == TranscriptionStatus.State.none)
        await model.read(found)

        let start = BilbyJSON.wholeSeconds(meeting.createdAt)
        #expect(model.notes(of: meeting.id) == [.interrupted(at: start.addingTimeInterval(found.duration))])
        #expect(found.duration > 0)
    }

    @Test func aCallNeverHeardBeforeACrashIsStillSaid() async throws {
        let meeting = try await record(stopped: false, callIsSilent: true)
        try await store.updateRecording(meeting.id) { $0.heardNothingFromTheCall = true }
        await load()
        try await wait { model.jobs.isEmpty }

        let found = try #require(model.meeting(meeting.id))
        await model.read(found)

        let start = BilbyJSON.wholeSeconds(meeting.createdAt)
        #expect(
            model.notes(of: meeting.id) == [
                .interrupted(at: start.addingTimeInterval(found.duration)), .callNeverHeard,
            ])
    }

    @Test func theNotesFollowTheMeetingIntoTheTrashAndBack() async throws {
        let meeting = try await record(stopped: false)
        await load()
        try await wait { model.jobs.isEmpty }

        model.moveToTrash(meeting.id)
        await model.read(try #require(model.deletedMeeting(meeting.id)))
        #expect(model.notes(of: meeting.id).count == 1)

        model.putBack(meeting.id)
        await model.read(try #require(model.meeting(meeting.id)))
        #expect(model.notes(of: meeting.id).count == 1)
    }

    @Test func theNotesWaitForTheLengthOfTheRecording() async throws {
        let meeting = try await record(stopped: false)
        assemblies.hold()
        await load()
        try await wait { isHalfAssembled(meeting.id) }
        await model.read(try #require(model.meeting(meeting.id)))
        #expect(model.notes(of: meeting.id).isEmpty)

        assemblies.release()
        try await wait { model.jobs.isEmpty }
        await model.read(try #require(model.meeting(meeting.id)))
        #expect(model.notes(of: meeting.id).count == 1)
    }

    @Test func aRecordingFinishedBeforeTheListIsReadAppearsOnce() async throws {
        let meeting = try await record()

        model.finish(meeting, with: nil)
        await load()
        try await wait { model.jobs.isEmpty }

        #expect(model.meetings.map(\.id) == [meeting.id])
        #expect(assemblies.started == [meeting.id])
    }

    @Test func withoutAnEngineItWaitsForAClick() async throws {
        await load()
        let meeting = try await record()

        model.finish(meeting, with: nil)
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try card(of: meeting.id).title == localized("Not transcribed yet"))
        let listed = try #require(model.meeting(meeting.id))
        #expect(model.rowStatus(of: listed) == .plain(localized("Not transcribed yet")))
    }

    @Test func aRecordingCutByACrashIsAssembledAtLaunchAndNothingIsSent() async throws {
        let engine = await addEngine()
        let meeting = try await record(stopped: false)
        assemblies.hold()

        await load()
        try await wait { isHalfAssembled(meeting.id) }
        let card = try card(of: meeting.id)
        #expect(card.title == localized("Preparing the audio"))
        #expect(card.share == 0.5)
        #expect(card.action == .transcribe)
        #expect(card.note.contains(try place(of: engine)))
        assemblies.release()
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try await store.recording(for: meeting.id).stopReason == .interrupted)
        #expect(model.meeting(meeting.id)?.transcription.state == TranscriptionStatus.State.none)
        #expect(try requests(to: engine) == 0)
        #expect(said.withLock { $0 }.isEmpty)
        #expect(center.posted.isEmpty)
    }

    @Test func aClickDuringTheRecoveryTranscribesOnceTheAudioIsReady() async throws {
        let engine = await addEngine()
        let meeting = try await record(stopped: false)
        assemblies.hold()
        await load()
        try await wait { isHalfAssembled(meeting.id) }

        model.perform(.transcribe, on: meeting.id, navigation: AppNavigation())
        #expect(try card(of: meeting.id).title == localized("Preparing the upload"))
        assemblies.release()
        try await wait { model.jobs.isEmpty }

        #expect(model.meeting(meeting.id)?.transcription.state == .done)
        #expect(try requests(to: engine) == 2)
        #expect(assemblies.started == [meeting.id])
    }

    @Test func theRecordingInProgressIsNeverRecovered() async throws {
        let engine = await addEngine()
        let meeting = try await record(stopped: false)
        model.startsRecording(meeting.id)

        await load()
        model.transcribe([meeting.id], with: engine)

        #expect(model.jobs.isEmpty)
        #expect(assemblies.started.isEmpty)
        #expect(try files(of: meeting.id) == Self.recorded)
        #expect(try await !store.recording(for: meeting.id).hasStopped)

        model.finish(meeting, with: nil)
        #expect(model.recordingInProgress == nil)
        try await wait { model.jobs.isEmpty }
        #expect(try files(of: meeting.id) == Self.assembled)
    }

    @Test func aRecordingHeldByAnotherBilbyIsNotShownAsAFailure() async throws {
        let meeting = try await record(stopped: false)
        let lock = try #require(try FolderLock(store.folder(for: meeting.id)))

        await load()
        try await wait { model.jobs.isEmpty }

        withExtendedLifetime(lock) {}
        #expect(assemblies.started == [meeting.id])
        #expect(try card(of: meeting.id).title == localized("Not transcribed yet"))
        #expect(try files(of: meeting.id) == Self.recorded)
    }

    @Test func leftoverFilesOfAnAssembledRecordingAreErased() async throws {
        let meeting = try await record()
        let segment = store.url(of: "microphone-1.caf", for: meeting.id)
        let sound = try Data(contentsOf: segment)
        try await RecordingAssembler(store: store).assemble(meeting.id)
        let audio = try Data(contentsOf: store.audioURL(for: meeting.id))
        try sound.write(to: segment)
        assemblies.hold()

        await load()
        #expect(model.jobs.isEmpty)
        assemblies.release()
        await model.diskWorkDone(for: meeting.id)

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try Data(contentsOf: store.audioURL(for: meeting.id)) == audio)
    }

    @Test func transcribingAnUnfinishedRecordingAssemblesItFirst() async throws {
        let engine = await addEngine()
        let meeting = try await record()
        assemblies.fail(with: CocoaError(.fileWriteOutOfSpace))
        await load()
        try await wait { model.jobs.isEmpty }
        #expect(try files(of: meeting.id) == Self.recorded)
        assemblies.fail(with: nil)

        model.transcribe([meeting.id], with: engine)
        #expect(model.jobs[meeting.id]?.step == .assembling(0))
        try await wait { model.jobs.isEmpty }

        #expect(model.meeting(meeting.id)?.transcription.state == .done)
        #expect(try requests(to: engine) == 2)
    }

    @Test func aFailedAssemblyKeepsTheRecordingAndCanBeTriedAgain() async throws {
        await load()
        let engine = await addEngine()
        let meeting = try await record()
        assemblies.fail(with: CocoaError(.fileWriteOutOfSpace))

        model.finish(meeting, with: engine.id)
        try await wait { model.jobs.isEmpty }

        let card = try card(of: meeting.id)
        #expect(card.title == localized("Bilby couldn’t prepare the upload"))
        #expect(card.isFailure)
        #expect(card.actions == [.retry])
        let advice = localized("Your Mac may be short of space.")
        let route = localized("It will go to \(try place(of: engine)).")
        #expect(card.note == localized("The audio is kept. \("\(route) \(advice)")"))
        #expect(
            said.withLock { $0 } == ["\("Appel"), \(localized("Bilby couldn’t prepare the upload"))"])
        #expect(try files(of: meeting.id) == Self.recorded)
        #expect(try await store.unfinishedRecordings(among: store.meetings()).map(\.id) == [meeting.id])

        assemblies.fail(with: nil)
        model.perform(.retry, on: meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(meeting.id)?.transcription.state == .done)
    }

    @Test func withoutAnEngineAFailedAssemblyCanStillBeTriedAgain() async throws {
        let meeting = try await record()
        assemblies.fail(with: CocoaError(.fileWriteOutOfSpace))
        await load()
        try await wait { model.jobs.isEmpty }
        #expect(try card(of: meeting.id).title == localized("Bilby couldn’t prepare the upload"))
        #expect(said.withLock { $0 }.isEmpty)
        assemblies.fail(with: nil)

        model.perform(.retry, on: meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try card(of: meeting.id).title == localized("Not transcribed yet"))
    }

    @Test func aRecordingWithoutAnySoundIsAWarningAndIsNotTriedAtEachLaunch() async throws {
        let engine = await addEngine()
        let meeting = try await record(seconds: 0)
        await load()
        try await wait { model.jobs.isEmpty }
        await model.diskWorkDone(for: meeting.id)

        let card = try card(of: meeting.id)
        #expect(card.title == localized("Nothing to transcribe"))
        #expect(
            card.note
                == localized("No sound was recorded, on your side or in the call. You can delete this meeting."))
        #expect(card.isWarning && !card.isFailure)
        #expect(card.actions == [.showInFinder])
        let listed = try #require(model.meeting(meeting.id))
        #expect(model.rowStatus(of: listed) == .warning(localized("Nothing to transcribe")))
        #expect(try await store.unfinishedRecordings(among: store.meetings()).isEmpty)
        #expect(try await store.meeting(meeting.id).transcription == listed.transcription)
        #expect(try files(of: meeting.id) == Self.recorded)
        #expect(try requests(to: engine) == 0)
    }

    @Test func cancellingKeepsAssembling() async throws {
        let engine = await addEngine()
        await load()
        let meeting = try await record()
        assemblies.hold()
        model.finish(meeting, with: engine.id)
        try await wait { isHalfAssembled(meeting.id) }

        model.cancel(meeting.id)
        #expect(try card(of: meeting.id).title == localized("Preparing the audio"))
        #expect(said.withLock { $0 } == [localized("Transcription cancelled. The audio is kept.")])
        model.cancel(meeting.id)
        #expect(said.withLock { $0 }.count == 1)
        assemblies.release()
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try card(of: meeting.id).title == localized("Not transcribed yet"))
        #expect(try requests(to: engine) == 0)
        #expect(assemblies.started == [meeting.id])
    }

    @Test func removingTheEngineKeepsAssembling() async throws {
        let engine = await addEngine()
        await load()
        let meeting = try await record()
        assemblies.hold()
        model.finish(meeting, with: engine.id)
        try await wait { isHalfAssembled(meeting.id) }

        let host = try #require(engines.account(for: engine)).host
        model.remove(engine)
        assemblies.release()
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(StubProtocol.requests(for: host).isEmpty)
    }

    @Test func trashingStopsTheAssemblyAndRecoveringStartsItAgain() async throws {
        let engine = await addEngine()
        await load()
        let meeting = try await record()
        assemblies.hold()
        model.finish(meeting, with: engine.id)
        try await wait { isHalfAssembled(meeting.id) }

        model.moveToTrash(meeting.id)
        await model.diskWorkDone(for: meeting.id)
        #expect(model.jobs.isEmpty)
        let trashed = try FileManager.default.contentsOfDirectory(atPath: store.deletedFolder(for: meeting.id).path)
        #expect(trashed.sorted() == Self.recorded)
        #expect(try await store.recentlyDeleted().first?.duration == 0)

        model.putBack(meeting.id)
        #expect(model.jobs[meeting.id]?.step == .assembling(0))
        assemblies.release()
        try await wait { model.jobs.isEmpty }
        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(model.meeting(meeting.id)?.transcription.state == TranscriptionStatus.State.none)
        #expect(try requests(to: engine) == 0)
    }

    @Test func assembliesGoTwoAtATimeAndDoNotHoldUpTranscriptions() async throws {
        let engine = await addEngine()
        let ready = try await record()
        try await RecordingAssembler(store: store).assemble(ready.id)
        let waiting = [try await record(), try await record(), try await record()].map(\.id)
        assemblies.hold()
        await load()
        try await wait { assemblies.started.count == 2 }

        model.transcribe([ready.id], with: engine)
        try await wait { model.jobs[ready.id] == nil }

        #expect(model.meeting(ready.id)?.transcription.state == .done)
        #expect(assemblies.started.count == 2)
        assemblies.release()
        try await wait { model.jobs.isEmpty }
        #expect(Set(assemblies.started) == Set(waiting))
        for id in waiting { #expect(try files(of: id) == Self.assembled) }
    }

    @Test(arguments: [MeetingStore.meetingFile, MeetingStore.recordingFile])
    func aRecordingFromANewerBilbyIsLeftAlone(file: String) async throws {
        let engine = await addEngine()
        let meeting = try await record(stopped: false)
        let url = store.url(of: file, for: meeting.id)
        let newer = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: #""formatVersion" : 1"#, with: #""formatVersion" : 2"#)
        try Data(newer.utf8).write(to: url)

        await load()
        try await wait { model.jobs.isEmpty }
        model.transcribe([meeting.id], with: engine)
        #expect(model.jobs.isEmpty)

        #expect(try files(of: meeting.id) == Self.recorded)
        #expect(try String(contentsOf: url, encoding: .utf8) == newer)
        #expect(
            try card(of: meeting.id).note
                == localized("This meeting comes from a newer version of Bilby. Update Bilby to transcribe it."))
        #expect(try requests(to: engine) == 0)
    }

    @Test func quittingWhileOnlyAssemblingDoesNotSpeakOfATranscription() async throws {
        let host = FakeDepartureHost()
        let departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)
        let meeting = try await record(stopped: false)
        assemblies.hold()
        await load()
        try await wait { isHalfAssembled(meeting.id) }

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        #expect(host.questions == [QuitQuestion(jobs: 1, importing: 0, isOnlyAssembling: true)])
        host.reply(.quitWhenDone)
        #expect(host.terminations == 0)
        assemblies.release()
        try await wait { host.terminations == 1 }
        #expect(try files(of: meeting.id) == Self.assembled)
    }

    @Test func theRecordingInProgressIsNotInTheList() async throws {
        await addEngine()
        let meeting = try await record(stopped: false)
        model.startsRecording(meeting.id)
        await load()

        #expect(model.meetings.isEmpty)
        model.moveToTrash(meeting.id)
        await model.diskWorkDone(for: meeting.id)

        #expect(model.deleted.isEmpty)
        #expect(try files(of: meeting.id) == Self.recorded)
    }

    @Test func finishingADeletedRecordingLeavesItDeletedUntilItIsRecovered() async throws {
        await load()
        let meeting = try await record()
        model.finish(meeting, with: nil)
        model.moveToTrash(meeting.id)

        model.finish(meeting, with: nil)
        #expect(model.meeting(meeting.id) == nil)
        #expect(model.deletedMeeting(meeting.id) != nil)

        model.putBack(meeting.id)
        try await wait { model.jobs.isEmpty }
        #expect(try files(of: meeting.id) == Self.assembled)
    }

    @Test func finishingTwiceSendsOnce() async throws {
        let engine = await addEngine()
        await load()
        let meeting = try await record()
        model.finish(meeting, with: engine.id)
        model.finish(meeting, with: engine.id)
        try await wait { model.jobs.isEmpty }

        model.finish(meeting, with: engine.id)
        try await wait { model.jobs.isEmpty }

        #expect(try requests(to: engine) == 2)
    }

    @Test func theLengthErasedIsTheLengthRecorded() async throws {
        await load()
        var meeting = try await record()
        meeting.duration = 754
        assemblies.hold()
        model.finish(meeting, with: nil)
        model.moveToTrash(meeting.id)

        let deleted = try #require(model.deletedMeeting(meeting.id))
        #expect(model.whatIsErased(from: deleted).contains(Wording.audioLength(754)))
        #expect(model.erasingMessage([deleted]).contains(Wording.audioLength(754)))
    }

    @Test func aRecordingOfUnknownLengthIsErasedWithoutInventingOne() async throws {
        assemblies.hold()
        let meeting = try await record(stopped: false)
        await load()
        model.moveToTrash(meeting.id)

        let deleted = try #require(model.deletedMeeting(meeting.id))
        #expect(!model.whatIsErased(from: deleted).contains(Wording.audioLength(0)))
        #expect(!model.erasingMessage([deleted]).contains(Wording.audioLength(0)))
    }

    @Test func aRefusedDeletionResumesTheAssembly() async throws {
        await load()
        let meeting = try await record()
        assemblies.hold()
        model.finish(meeting, with: nil)
        try await wait { isHalfAssembled(meeting.id) }
        try Data().write(to: store.deletedRoot)

        model.moveToTrash(meeting.id)
        await model.diskWorkDone(for: meeting.id)
        assemblies.release()
        try await wait { model.jobs.isEmpty }

        #expect(model.meeting(meeting.id) != nil)
        #expect(try files(of: meeting.id) == Self.assembled)
    }

    @Test func aDamagedSegmentIsNotBlamedOnTheDisk() async throws {
        let meeting = try await record()
        try Data(repeating: 7, count: 5_000).write(to: store.url(of: "microphone-1.caf", for: meeting.id))
        await load()
        try await wait { model.jobs.isEmpty }

        let card = try card(of: meeting.id)
        #expect(card.title == localized("Bilby can’t read the audio of this meeting"))
        #expect(card.note == localized("Its file is damaged, or no longer in the meeting’s folder."))
        #expect(card.actions == [.showInFinder, .retry])
        #expect(try files(of: meeting.id) == Self.recorded)
    }

    @Test func silenceFoundTooEarlyDoesNotHideTheSoundThatFollows() async throws {
        let recording = Recording(startedAt: .now)
        let meeting = Meeting.recorded(recording, title: "Appel")
        try await store.create(meeting, recording: recording)
        await load()
        try await wait { model.jobs.isEmpty }
        await model.diskWorkDone(for: meeting.id)
        #expect(try await store.meeting(meeting.id).transcription.error == .noSpeech)

        let segment = try await store.updateRecording(meeting.id) { try $0.openSegment(.microphone, at: 0) }
        try TestAudio.tonesWithSilence(
            at: store.url(of: segment, for: meeting.id), parts: [(2, true)], channels: 1)

        #expect(try await store.unfinishedRecordings(among: store.meetings()).map(\.id) == [meeting.id])
        model.finish(meeting, with: nil)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(meeting.id)?.transcription == TranscriptionStatus(state: .none))
    }

    @Test func recoveriesAreNotCountedAsTranscriptions() async throws {
        let engine = await addEngine()
        let ready = try await record()
        try await RecordingAssembler(store: store).assemble(ready.id)
        let cut = try await record(stopped: false)
        assemblies.hold()
        isPreparationHeld.withLock { $0 = true }
        await load()
        try await wait { isHalfAssembled(cut.id) }
        model.transcribe([ready.id], with: engine)
        let host = FakeDepartureHost()
        let departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)

        _ = departure.shouldTerminate(isSystemQuit: false)

        #expect(host.questions == [QuitQuestion(jobs: 1, importing: 0)])
        host.reply(.stay)
        isPreparationHeld.withLock { $0 = false }
        assemblies.release()
        try await wait { model.jobs.isEmpty }
    }

    @Test func finishingAgainAfterCancellingSendsNothing() async throws {
        let engine = await addEngine()
        await load()
        let meeting = try await record()
        assemblies.hold()
        model.finish(meeting, with: engine.id)
        model.cancel(meeting.id)

        model.finish(meeting, with: engine.id)
        assemblies.release()
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try requests(to: engine) == 0)
    }

    @Test func tryingAFailedRecoveryAgainSendsNothing() async throws {
        let engine = await addEngine()
        let meeting = try await record(stopped: false)
        assemblies.fail(with: CocoaError(.fileWriteOutOfSpace))
        await load()
        try await wait { model.jobs.isEmpty }
        let advice = localized("Your Mac may be short of space.")
        #expect(try card(of: meeting.id).note == localized("The audio is kept. \(advice)"))
        assemblies.fail(with: nil)

        model.perform(.retry, on: meeting.id, navigation: AppNavigation())
        try await wait { model.jobs.isEmpty }

        #expect(try files(of: meeting.id) == Self.assembled)
        #expect(try card(of: meeting.id).action == .transcribe)
        #expect(try requests(to: engine) == 0)
    }
}
