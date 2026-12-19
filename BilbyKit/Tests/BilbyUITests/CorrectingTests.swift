import AppKit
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
struct CorrectingTests {
    nonisolated private static let answer =
        #"{"text":"Hello Salut","segments":[{"start":0,"end":1,"text":"Hello","speaker":"speaker_0"},{"start":1,"end":2,"text":"Salut","speaker":"speaker_1"}]}"#

    private let folder = Scratch.folder.appending(path: "corrections")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let said = OSAllocatedUnfairLock(initialState: [String]())
    private let undo = UndoManager()
    private let created = Date(timeIntervalSince1970: 1_796_982_072)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder),
            defaults: try Scratch.defaults())
        let said = said
        model = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(store: store, client: client, workFolder: folder.appending(path: "upload")),
            notices: try .fake(), defaults: try Scratch.defaults()
        ) { text, _ in said.withLock { $0.append(text) } }
        undo.groupsByEvent = false
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func addEngine(status: Int = 200) -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        answer(host, status: status)
        return engines.add(
            Engine(name: "Mini", accountID: account.id, model: "voxtral"), account: account, key: "key", testing: false)
    }

    private func answer(_ host: String, status: Int) {
        StubProtocol.register(host: host) { _ in
            status == 200 ? (200, [:], Data(Self.answer.utf8)) : (status, [:], Data("busy".utf8))
        }
    }

    private var call: [Segment] {
        [
            Segment(start: 0, end: 2, track: .system, speaker: "speaker_1", text: "On attend la réponse de Mao."),
            Segment(start: 2, end: 4, track: .system, speaker: "speaker_1", text: "Ensuite on signe."),
            Segment(start: 5, end: 7, track: .microphone, text: "D’accord."),
            Segment(start: 9, end: 11, track: .microphone, text: "Le camion arrive à 14 h."),
        ]
    }

    @discardableResult
    private func stored(
        _ title: String = "Appel", timing: Timing = .segment, edits: Edits? = nil, at date: Date? = nil,
        failing engine: Engine? = nil
    ) async throws -> UUID {
        let date = date ?? created
        var meeting = Meeting(title: title, createdAt: date, origin: Origin(kind: .recorded), duration: 60)
        let transcript = Transcript(
            createdAt: date, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
            timing: timing, segments: call)
        meeting.transcription = TranscriptionStatus(
            state: engine == nil ? .done : .failed, error: engine == nil ? nil : .unauthorized, engineID: engine?.id,
            result: TranscriptionResult(
                engine: transcript.engine, timing: timing, voices: transcript.voices, finishedAt: date, elapsed: 1))
        try await store.create(meeting)
        try await store.saveTranscript(transcript, responses: [], for: meeting.id)
        if let edits { try await store.save(edits, for: meeting.id, settingAside: false) }
        return meeting.id
    }

    private func show(_ id: UUID) async throws {
        model.open(id)
        await model.read(try #require(model.meeting(id)))
    }

    private func opened(timing: Timing = .segment, edits: Edits? = nil) async throws -> UUID {
        let id = try await stored(timing: timing, edits: edits)
        await model.load()
        try await show(id)
        return id
    }

    private func transcribed() async throws -> UUID {
        addEngine()
        await model.load()
        let id = model.importFiles([try audio("appel.wav", seconds: 2)])[0]
        try await wait { model.jobs.isEmpty }
        try await show(id)
        return id
    }

    private func passages(_ id: UUID) -> [String] {
        model.text(of: id)?.layout.passages.map(\.text) ?? []
    }

    private func onDisk(_ id: UUID) async throws -> Edits? {
        await model.diskWorkDone(for: id)
        guard
            case .edits(let edits) = await store.edits(
                for: id, fitting: try #require(try await store.transcript(for: id)))
        else { return nil }
        return edits
    }

    private func undoable(_ action: () -> Void) {
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }

    private func lockFolder(of id: UUID, _ isLocked: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: isLocked ? 0o555 : 0o755], ofItemAtPath: store.folder(for: id).path)
    }

    @Test func aCorrectionShowsAtOnceIsMarkedAndWritesOnlyItsSegment() async throws {
        let id = try await opened()

        model.correct(0, of: id, to: "On attend la réponse de Mahaut. Ensuite on signe.")

        #expect(passages(id).first == "On attend la réponse de Mahaut. Ensuite on signe.")
        #expect(model.text(of: id)?.layout.correctedCount == 1)
        #expect(model.text(of: id)?.layout.text.string.contains(TranscriptLayout.correctedWord) == true)
        #expect(said.withLock { $0 }.last == localized("Passage corrected"))
        #expect(
            try await onDisk(id)?.segments == [Edits.SegmentEdit(index: 0, text: "On attend la réponse de Mahaut.")])
        model.copyTranscript(of: id)
        let copied = model.pasteboard.string(forType: .string) ?? ""
        #expect(copied.contains("Mahaut"))
        #expect(!copied.contains(TranscriptLayout.correctedWord))
    }

    @Test func undoAndRedoACorrectionAndSayIt() async throws {
        model.undoManager = undo
        let id = try await opened()
        undoable { model.correct(0, of: id, to: "On attend Mahaut. Ensuite on signe.") }
        #expect(undo.undoActionName == localized("Correction"))

        undo.undo()
        #expect(passages(id).first == "On attend la réponse de Mao. Ensuite on signe.")
        #expect(said.withLock { $0 }.last == localized("Undone: correction"))
        #expect(try await onDisk(id)?.segments.isEmpty == true)
        undo.redo()
        #expect(passages(id).first == "On attend Mahaut. Ensuite on signe.")
        #expect(said.withLock { $0 }.last == localized("Redone: correction"))
        #expect(try await onDisk(id)?.segments.count == 1)
    }

    @Test func theEngineTextComesBackAndUndoKeepsTheCorrection() async throws {
        model.undoManager = undo
        let id = try await opened()
        undoable { model.correct(0, of: id, to: "On attend Mahaut. Ensuite on signe.") }
        #expect(model.text(of: id)?.engineText(of: 0) == "On attend la réponse de Mao. Ensuite on signe.")

        undoable { model.restoreEngineText(0, of: id) }

        #expect(passages(id).first == "On attend la réponse de Mao. Ensuite on signe.")
        #expect(model.text(of: id)?.layout.hasCorrectedPlaces == false)
        #expect(undo.undoActionName == localized("Engine’s Text"))
        #expect(said.withLock { $0 }.last == localized("Engine’s text restored"))
        #expect(try await onDisk(id)?.segments.isEmpty == true)
        undo.undo()
        #expect(passages(id).first == "On attend Mahaut. Ensuite on signe.")
        #expect(said.withLock { $0 }.last == localized("Undone: engine’s text"))
        #expect(try await onDisk(id)?.segments.count == 1)
        undo.redo()
        #expect(passages(id).first == "On attend la réponse de Mao. Ensuite on signe.")
        #expect(said.withLock { $0 }.last == localized("Redone: engine’s text"))
    }

    @Test func aTextAbandonedWithEscapeComesBackWithRedo() async throws {
        let events = UndoManager()
        model.undoManager = events
        let id = try await opened()

        model.abandon(0, of: id, typed: "On attend Mahaut. Ensuite on signe.")

        #expect(passages(id).first == "On attend la réponse de Mao. Ensuite on signe.")
        #expect(!events.canUndo)
        #expect(events.canRedo)
        #expect(try await onDisk(id) == nil)
        events.redo()
        #expect(passages(id).first == "On attend Mahaut. Ensuite on signe.")
        #expect(try await onDisk(id)?.segments.count == 1)
    }

    @Test func nothingChangedLeavesNothingToUndo() async throws {
        model.undoManager = undo
        let id = try await opened()

        model.correct(0, of: id, to: " On attend la réponse de Mao.  Ensuite on signe. ")
        model.abandon(0, of: id, typed: "On attend la réponse de Mao. Ensuite on signe.")

        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
        #expect(model.text(of: id)?.layout.correctedCount == 0)
    }

    @Test func anEmptiedPassageIsRemovedAndPutBackGivesTheEngineText() async throws {
        let id = try await opened()

        model.correct(1, of: id, to: "")
        #expect(model.text(of: id)?.layout.passages[1].isRemoved == true)
        #expect(said.withLock { $0 }.last == localized("Passage removed. Command Z to undo"))
        #expect(try await onDisk(id)?.segments == [Edits.SegmentEdit(index: 2, text: "")])
        model.copyTranscript(of: id)
        #expect(model.pasteboard.string(forType: .string)?.contains("D’accord") == false)

        model.restore(1, of: id)
        #expect(model.text(of: id)?.layout.passages[1].isRemoved == false)
        #expect(said.withLock { $0 }.last == localized("Engine’s text restored"))
        #expect(try await onDisk(id)?.segments.isEmpty == true)
    }

    @Test func aCorrectionThatCannotBeWrittenStaysOnScreenAndSaysSo() async throws {
        let id = try await opened()
        try lockFolder(of: id, true)
        defer { try? lockFolder(of: id, false) }

        model.correct(0, of: id, to: "On attend Mahaut. Ensuite on signe.")
        await model.diskWorkDone(for: id)

        #expect(
            model.namesNotSaved[id] == localized("Correction not saved: Bilby can’t write to the meeting’s folder."))
        #expect(said.withLock { $0 }.last == model.namesNotSaved[id])
        #expect(passages(id).first == "On attend Mahaut. Ensuite on signe.")
        try lockFolder(of: id, false)
        model.retryNames(of: id)
        #expect(try await onDisk(id)?.segments.count == 1)
        #expect(model.namesNotSaved[id] == nil)
    }

    @Test func aCorrectionThatIsNotSavedSaysWhyInWords() {
        #expect(
            MeetingsModel.notSaved(CocoaError(.fileWriteOutOfSpace), corrections: true)
                == localized("Correction not saved: your Mac is out of space."))
    }

    @Test func correctingIsLockedWithoutTimesDuringATranscriptionAndInADeletedMeeting() async throws {
        let untimed = try await stored("Sans heures", timing: .none, at: created.addingTimeInterval(60))
        let id = try await opened()
        #expect(model.canCorrect(id))

        try await show(untimed)
        #expect(!model.canCorrect(untimed))
        model.correct(0, of: untimed, to: "Autre chose.")
        #expect(model.text(of: untimed)?.layout.correctedCount == 0)

        try await show(id)
        model.moveToTrash(id)
        #expect(!model.canCorrect(id))
    }

    @Test func transcribingAgainAsksBeforeLosingCorrectionsAndForgetsTheirUndo() async throws {
        model.undoManager = undo
        let id = try await transcribed()
        undoable { model.correct(0, of: id, to: "Bonjour.") }
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.afterLosingNames?.corrections == 1)
        #expect(model.afterLosingNames?.losesNames == false)
        #expect(model.jobs.isEmpty)
        model.keepNames()
        navigation.cancelDialog()

        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)
        #expect(model.jobs[id] != nil)
        #expect(!model.canCorrect(id))
        try await wait { model.jobs.isEmpty }
        try await show(id)
        #expect(model.text(of: id)?.layout.correctedCount == 0)
        #expect(!undo.canUndo)
    }

    @Test func transcribingAgainFirstKeepsWhatIsBeingTypedThenAsks() async throws {
        let id = try await transcribed()
        model.endTyping = { [model] in model.correct(0, of: id, to: "Bonjour.") }
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)

        #expect(model.text(of: id)?.layout.passages.first?.text == "Bonjour.")
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.afterLosingNames?.corrections == 1)
        #expect(model.jobs.isEmpty)
    }

    @Test func theOldTextCannotBeCorrectedOrNamedOnceANewOneIsSaved() async throws {
        let id = try await transcribed()
        let old = try #require(model.text(of: id)?.transcript.createdAt)
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)
        try await wait { model.jobs.isEmpty }

        #expect(model.text(of: id)?.transcript.createdAt == old)
        #expect(!model.canCorrect(id))
        #expect(!model.canName(id))
        try await show(id)
        #expect(model.canCorrect(id))
        model.correct(0, of: id, to: "Bonjour.", madeOn: .distantPast)
        #expect(model.text(of: id)?.layout.correctedCount == 0)
        #expect(try await onDisk(id)?.segments.isEmpty != false)
    }

    @Test func deletingWhileTheNewTextIsSavedSaysNothingWasCancelledAndKeepsItsUndo() async throws {
        model.undoManager = undo
        let id = try await transcribed()
        let navigation = AppNavigation()
        model.retranscribe(id, navigation: navigation)
        let job = try #require(model.jobs[id])
        job.isSaving = true

        undoable { model.moveToTrash(id) }
        try await wait { model.jobs.isEmpty }

        let title = try #require(model.deleted.first?.title)
        #expect(said.withLock { $0 }.contains(localized("\(title) moved to Recently Deleted")))
        #expect(undo.canUndo)
    }

    @Test func aNewKeySkipsTheMeetingsThatWouldLoseCorrections() async throws {
        let id = try await transcribed()
        model.correct(0, of: id, to: "Bonjour.")
        let engine = try #require(engines.defaultEngine)
        answer(engines.account(for: engine)?.host ?? "", status: 401)
        let navigation = AppNavigation()
        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.transcription.error == .unauthorized)

        #expect(model.waitingForKey(of: engine).isEmpty)
        answer(engines.account(for: engine)?.host ?? "", status: 200)
        model.saveKey("new-key", andRetryWith: engine)
        #expect(model.jobs.isEmpty)
    }

    @Test func transcribingAgainWhileTheLaunchScanRunsReadsTheCorrectionsFirst() async throws {
        _ = addEngine()
        let id = try await stored(edits: Edits(transcriptCreatedAt: created).correcting(0, to: "On attend Mahaut."))
        model.namesScan = Task {}
        await model.load()
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)

        try await wait { navigation.dialog != nil || !model.jobs.isEmpty }
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.afterLosingNames?.corrections == 1)
        #expect(model.jobs.isEmpty)
    }

    @Test func aNewKeyWhileTheLaunchScanRunsLeavesUnreadCorrectionsAlone() async throws {
        let engine = addEngine()
        let id = try await stored(
            edits: Edits(transcriptCreatedAt: created).correcting(0, to: "On attend Mahaut."), failing: engine)
        model.namesScan = Task {}
        await model.load()

        model.saveKey("new-key", andRetryWith: engine)

        #expect(model.jobs[id] == nil)
    }

    @Test func aNewKeyStillRestartsAMeetingWithNothingToLoseOnceScanned() async throws {
        let engine = addEngine()
        let id = try await stored(failing: engine)
        await model.load()

        model.saveKey("new-key", andRetryWith: engine)

        #expect(model.jobs[id] != nil)
    }

    private func retranscribing(_ id: UUID) throws -> String {
        let engine = try #require(engines.defaultEngine)
        let host = try #require(engines.account(for: engine)?.host)
        StubProtocol.hold(host: host)
        let navigation = AppNavigation()
        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)
        return host
    }

    @Test func undoDuringATranscriptionKeepsTheStepForAfterwards() async throws {
        model.undoManager = undo
        let id = try await transcribed()
        undoable { model.correct(0, of: id, to: "Bonjour.") }
        let host = try retranscribing(id)
        defer { StubProtocol.release(host: host) }
        #expect(model.jobs[id] != nil)

        undo.undo()

        #expect(passages(id).first == "Bonjour.")
        #expect(said.withLock { $0 }.last == localized("Can’t undo while this meeting is being transcribed again"))
        try await wait { undo.canUndo }
        #expect(undo.undoActionName == localized("Correction"))
        model.cancel(id)
        try await wait { model.jobs.isEmpty }
        undo.undo()
        #expect(passages(id).first == "Hello")
        #expect(said.withLock { $0 }.last == localized("Undone: correction"))
    }

    @Test func redoDuringATranscriptionKeepsTheStepForAfterwards() async throws {
        model.undoManager = undo
        let id = try await transcribed()
        undoable { model.correct(0, of: id, to: "Bonjour.") }
        undo.undo()
        let host = try retranscribing(id)
        defer { StubProtocol.release(host: host) }

        undo.redo()

        #expect(passages(id).first == "Hello")
        #expect(said.withLock { $0 }.last == localized("Can’t redo while this meeting is being transcribed again"))
        try await wait { undo.canRedo }
        model.cancel(id)
        try await wait { model.jobs.isEmpty }
        undo.redo()
        #expect(passages(id).first == "Bonjour.")
    }

    @Test func undoingAStepOfAnotherMeetingShowsThatMeetingFirst() async throws {
        model.undoManager = undo
        let first = try await stored("Premier")
        let second = try await stored("Second", at: created.addingTimeInterval(60))
        await model.load()
        try await show(first)
        undoable { model.correct(0, of: first, to: "On attend Mahaut. Ensuite on signe.") }
        try await show(second)

        undo.undo()

        #expect(model.selectedID == first)
        await model.read(try #require(model.meeting(first)))
        #expect(passages(first).first == "On attend la réponse de Mao. Ensuite on signe.")
        #expect(said.withLock { $0 }.last == localized("Undone: correction"))
        #expect(try await onDisk(first)?.segments.isEmpty == true)
        #expect(passages(second).isEmpty)
    }

    @Test func undoingANameOfAnotherMeetingSaysTheNamesOnceItIsShown() async throws {
        model.undoManager = undo
        let first = try await stored("Premier")
        let second = try await stored("Second", at: created.addingTimeInterval(60))
        await model.load()
        try await show(first)
        let voice = try #require(model.text(of: first)?.labels.keys.first { $0 != .me })
        undoable { model.name(voice, of: first, as: "Camille") }
        try await show(second)
        let before = said.withLock { $0 }.count

        undo.undo()
        await model.read(try #require(model.meeting(first)))

        #expect(model.selectedID == first)
        #expect(model.text(of: first)?.names.isNamed(voice) == false)
        let told = said.withLock { $0 }.dropFirst(before)
        #expect(told.count == 1)
        #expect(told.first?.hasPrefix("Camille") == true)
    }

    @Test func aStartedSaveCannotBeCancelledAnymore() async throws {
        let id = try await transcribed()
        model.transcribe([id], with: engines.defaultEngine)
        let job = try #require(model.jobs[id])

        job.isSaving = true
        model.cancel(id)

        #expect(model.jobs[id] === job)
        let meeting = try #require(model.meeting(id))
        #expect(model.card(for: meeting, now: .now)?.action == nil)
        #expect(model.action(during: job) == nil)
        try await wait { model.jobs.isEmpty }
    }

    @Test func aTranscriptionInProgressSaysTheTextStays() async throws {
        let id = try await transcribed()
        model.correct(0, of: id, to: "Bonjour.")
        let engine = try #require(engines.defaultEngine)
        StubProtocol.register(host: engines.account(for: engine)?.host ?? "") { _ in nil }
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)

        let meeting = try #require(model.meeting(id))
        let note = try #require(model.card(for: meeting, now: .now)?.note)
        #expect(
            note.hasSuffix(
                localized(
                    "Your text and corrections stay here until it’s done. Meanwhile, you can read and listen, but not correct."
                )))
        model.cancel(id)
    }

    @Test func quittingKeepsTheTypedCorrectionAndWaitsForIt() async throws {
        let host = FakeDepartureHost()
        let departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)
        let id = try await opened()
        model.endTyping = { [model] in model.correct(0, of: id, to: "On attend Mahaut. Ensuite on signe.") }

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        try await wait { host.terminations == 1 }
        #expect(try await onDisk(id)?.segments.count == 1)
    }

    @Test func aCorrectionThatCannotBeSavedKeepsBilbyOpenAndSaysWhat() async throws {
        let host = FakeDepartureHost()
        let departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)
        let id = try await opened()
        try FileManager.default.createDirectory(
            at: store.url(of: MeetingStore.editsFile, for: id), withIntermediateDirectories: false)
        model.correct(0, of: id, to: "On attend Mahaut. Ensuite on signe.")
        await model.diskWorkDone(for: id)

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        try await wait { model.failure != nil }
        #expect(model.failure == localized("Bilby didn’t quit: the corrections of “\("Appel")” couldn’t be saved."))
        #expect(host.terminations == 0)
    }

    @Test func namesAndCorrectionsLiveTogether() async throws {
        let id = try await opened()

        model.name(.number(1), of: id, as: "Camille")
        model.correct(0, of: id, to: "On attend Mahaut. Ensuite on signe.")
        model.name(.me, of: id, as: "Alix")

        let layout = try #require(model.text(of: id)?.layout)
        #expect(layout.passages.first?.text == "On attend Mahaut. Ensuite on signe.")
        let shown = layout.text.string as NSString
        #expect(layout.heads.map { shown.substring(with: $0.name) } == ["Camille", "Alix"])
        let saved = try #require(try await onDisk(id))
        #expect(saved.segments.count == 1)
        #expect(saved.name(of: .microphone) == "Alix")
    }
}
