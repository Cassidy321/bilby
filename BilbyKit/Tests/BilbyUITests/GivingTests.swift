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
struct GivingTests {
    nonisolated private static let answer =
        #"{"text":"Hello Salut","segments":[{"start":0,"end":1,"text":"Hello","speaker":"speaker_0"},{"start":1,"end":2,"text":"Salut","speaker":"speaker_1"}]}"#

    private let folder = Scratch.folder.appending(path: "giving")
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

    @discardableResult
    private func addEngine(silent: Bool = false) -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        StubProtocol.register(host: host) { _ in silent ? nil : (200, [:], Data(Self.answer.utf8)) }
        return engines.add(
            Engine(name: "Mini", accountID: account.id, model: "voxtral"), account: account, key: "key", testing: false)
    }

    private var call: [Segment] {
        [
            Segment(start: 0, end: 2, track: .system, speaker: "speaker_1", text: "Bonjour à tous."),
            Segment(start: 2, end: 4, track: .microphone, text: "Oui, bonjour."),
            Segment(start: 5, end: 7, track: .system, speaker: "speaker_2", text: "Parfait."),
            Segment(start: 8, end: 10, track: .system, speaker: "speaker_1", text: "On commence.\nD’abord le budget."),
            Segment(start: 11, end: 13, track: .system, speaker: "speaker_2", text: "D’accord."),
        ]
    }

    private var camille: VoiceLabel { VoiceLabel(track: .system, speaker: "speaker_1") }
    private var idriss: VoiceLabel { VoiceLabel(track: .system, speaker: "speaker_2") }

    @discardableResult
    private func stored(
        _ title: String = "Appel", timing: Timing = .segment, edits: Edits? = nil, at date: Date? = nil
    ) async throws -> UUID {
        let date = date ?? created
        var meeting = Meeting(title: title, createdAt: date, origin: Origin(kind: .recorded), duration: 60)
        let transcript = Transcript(
            createdAt: date, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
            timing: timing, segments: call)
        meeting.transcription = TranscriptionStatus(
            state: .done,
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

    private func layout(_ id: UUID) throws -> TranscriptLayout {
        try #require(model.text(of: id)?.layout)
    }

    private func voices(_ id: UUID) throws -> [Voice?] {
        try layout(id).passages.map(\.voice)
    }

    private func heads(_ id: UUID) throws -> [String] {
        let layout = try layout(id)
        let text = layout.text.string as NSString
        return layout.heads.map { text.substring(with: $0.name) }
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

    private func voice(_ number: Int) -> String { localized("Voice \(number)") }

    @Test func aTurnGivenToAnotherVoiceChangesThatTurnAloneAndIsWritten() async throws {
        let id = try await opened()
        #expect(try voices(id) == [.number(1), .me, .number(2), .number(1), .number(1), .number(2)])

        let given = model.give(3, of: id, to: .number(2))

        #expect(given == .number(2))
        #expect(try voices(id) == [.number(1), .me, .number(2), .number(2), .number(2), .number(2)])
        #expect(try heads(id) == [voice(1), localized("Me"), voice(2)])
        #expect(try layout(id).givenCount == 1)
        #expect(try layout(id).correctedCount == 0)
        #expect(said.withLock { $0 }.last == localized("Passage moved to \(voice(2))"))
        let edits = try #require(try await onDisk(id))
        let idrissID = try #require(edits.voices.first { $0.label == idriss }?.id)
        #expect(edits.segments == [.init(index: 3, voice: idrissID)])
        #expect(edits.voices == [.init(id: idrissID, track: .system, speaker: "speaker_2")])
        #expect(try await store.transcript(for: id)?.segments == call)
    }

    @Test func theWholeTurnOnScreenMovesAndSegmentsBackWithTheirOwnVoiceLoseTheirEntry() async throws {
        let id = try await opened()
        model.give(3, of: id, to: .number(2))

        model.give(2, of: id, to: .number(1))

        #expect(try voices(id) == [.number(1), .me, .number(1), .number(1), .number(1), .number(1)])
        #expect(try heads(id) == [voice(1), localized("Me"), voice(1)])
        let edits = try #require(try await onDisk(id))
        let camilleID = try #require(edits.voices.first { $0.label == camille }?.id)
        #expect(edits.segments == [.init(index: 2, voice: camilleID), .init(index: 4, voice: camilleID)])
        #expect(edits.voices.count == 1)
    }

    @Test func aParagraphOfASegmentGivesTheWholeSegment() async throws {
        let id = try await opened()

        model.give(4, of: id, to: .me)

        #expect(try voices(id)[3...4] == [.me, .me])
        #expect(try await onDisk(id)?.givenVoices == [3: .microphone])
    }

    @Test func givingATurnToTheVoiceItHasChangesNothing() async throws {
        model.undoManager = undo
        let id = try await opened()

        #expect(model.give(2, of: id, to: .number(2)) == .number(2))

        #expect(!undo.canUndo)
        #expect(try await onDisk(id) == nil)
    }

    @Test func aNewVoiceComesAfterTheEngineVoicesAndIsNamedLikeAnyOther() async throws {
        model.undoManager = undo
        let id = try await opened()
        let counted = try #require(model.meeting(id)?.transcription.result?.voices)

        var added: Voice?
        undoable { added = model.give(2, of: id, to: nil) }

        #expect(added == .number(3))
        #expect(try voices(id)[2] == .number(3))
        #expect(said.withLock { $0 }.last == localized("Passage moved to \(voice(3))"))
        #expect(model.speakers(of: id) == [.me, .number(1), .number(2), .number(3)])
        undoable { model.name(.number(3), of: id, as: "Lina") }
        #expect(try heads(id)[2] == "Lina")
        let edits = try #require(try await onDisk(id))
        #expect(edits.voices.contains(.init(id: 1, name: "Lina")))
        #expect(model.meeting(id)?.transcription.result?.voices == counted + 1)
        #expect(model.suggestedNames(for: .number(1), of: id, typed: "") == [SuggestedName(name: "Lina", isHere: true)])

        undo.undo()
        undo.undo()
        #expect(try voices(id)[2] == .number(2))
        #expect(model.speakers(of: id) == [.me, .number(1), .number(2)])
        #expect(try await onDisk(id)?.voices.isEmpty == true)
        #expect(model.meeting(id)?.transcription.result?.voices == counted)
    }

    @Test func aVoiceWhoseEveryTurnIsGivenAwayIsNoLongerOffered() async throws {
        let id = try await opened()

        model.give(2, of: id, to: .number(1))
        model.give(5, of: id, to: .number(1))

        #expect(model.speakers(of: id) == [.me, .number(1)])
    }

    @Test func aJoinedGroupIsOfferedOnceAndTakesThePassageUnderItsName() async throws {
        let id = try await opened(
            edits: Edits(transcriptCreatedAt: created).naming(camille, "Camille").joining(idriss, to: camille))
        #expect(model.speakers(of: id) == [.me, .number(1)])

        model.give(1, of: id, to: .number(1))

        #expect(try voices(id)[1] == .number(1))
        #expect(try heads(id) == ["Camille", "Camille", "Camille", "Camille"])
        #expect(said.withLock { $0 }.last == localized("Passage moved to \("Camille")"))
    }

    @Test func undoAndRedoGivingAPassageAndSayIt() async throws {
        model.undoManager = undo
        let other = try await stored("Autre", at: created.addingTimeInterval(30))
        let id = try await opened()
        undoable { model.give(3, of: id, to: .number(2)) }
        #expect(undo.undoActionName == localized("Passage’s Voice"))

        undo.undo()
        #expect(try voices(id)[3] == .number(1))
        #expect(said.withLock { $0 }.last == localized("Undone: passage’s voice"))
        #expect(try await onDisk(id)?.segments.isEmpty == true)
        undo.redo()
        #expect(try voices(id)[3] == .number(2))
        #expect(said.withLock { $0 }.last == localized("Redone: passage’s voice"))

        try await show(other)
        undo.undo()
        #expect(model.selectedID == id)
        await model.read(try #require(model.meeting(id)))
        #expect(try voices(id)[3] == .number(1))
        #expect(said.withLock { $0 }.last == localized("Undone: passage’s voice"))
        #expect(try await onDisk(id)?.segments.isEmpty == true)
    }

    @Test func givingIsLockedLikeCorrecting() async throws {
        let engine = addEngine(silent: true)
        let untimed = try await stored("Sans heures", timing: .none, at: created.addingTimeInterval(60))
        let id = try await opened()

        model.transcribe([id], with: engine)
        #expect(model.give(3, of: id, to: .number(2)) == nil)
        #expect(try voices(id)[3] == .number(1))
        model.cancel(id)
        #expect(model.give(3, of: id, to: .number(2)) == .number(2))

        model.moveToTrash(id)
        #expect(model.give(2, of: id, to: .number(1)) == nil)

        try await show(untimed)
        #expect(model.give(2, of: untimed, to: .number(1)) == nil)
    }

    @Test func anUndoDuringATranscriptionIsKeptForLater() async throws {
        model.undoManager = undo
        let engine = addEngine(silent: true)
        let id = try await opened()
        undoable { model.give(3, of: id, to: .number(2)) }

        let navigation = AppNavigation()
        model.transcribeAgain(id, with: engine, navigation: navigation) { model.transcribe([id], with: engine) }
        navigation.finishDialog()
        model.loseNames(of: id)
        #expect(model.jobs[id] != nil)
        undo.undo()

        #expect(try voices(id)[3] == .number(2))
        #expect(said.withLock { $0 }.last == localized("Can’t undo while this meeting is being transcribed again"))
        model.cancel(id)
        try await wait { undo.canUndo }
        undo.undo()
        #expect(try voices(id)[3] == .number(1))
    }

    @Test func givenTurnsCountAsCorrectionsWhenTranscribingAgain() async throws {
        model.undoManager = undo
        addEngine()
        await model.load()
        let id = model.importFiles([try audio("appel.wav", seconds: 2)])[0]
        try await wait { model.jobs.isEmpty }
        try await show(id)
        undoable { model.correct(0, of: id, to: "Bonjour.") }
        undoable { model.give(1, of: id, to: .number(1)) }
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)

        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.afterLosingNames?.corrections == 2)
        model.keepNames()
        navigation.cancelDialog()
        undo.undo()
        model.retranscribe(id, navigation: navigation)
        #expect(model.afterLosingNames?.corrections == 1)
    }

    @Test func aGivenTurnAloneAsksBeforeTranscribingAgain() async throws {
        let id = try await opened()
        model.give(3, of: id, to: .number(2))
        #expect(model.risksNames(id, lacksTimes: false) == true)
        #expect(model.hasCorrections(id))
    }

    @Test func aGivenPassageIsCopiedUnderItsNewVoice() async throws {
        let id = try await opened(edits: Edits(transcriptCreatedAt: created).naming(idriss, "Idriss"))

        model.give(3, of: id, to: .number(2))
        model.copyTranscript(of: id)

        let copied = model.pasteboard.string(forType: .string) ?? ""
        #expect(copied.contains("Idriss · 0:05\nParfait.\nOn commence.\nD’abord le budget.\nD’accord."))
    }

    @Test func givenVoicesSurviveReadingTheMeetingAgain() async throws {
        let other = try await stored("Autre", at: created.addingTimeInterval(30))
        let id = try await opened()
        let added = model.give(3, of: id, to: nil)
        model.name(try #require(added), of: id, as: "Lina")
        await model.diskWorkDone(for: id)

        try await show(other)
        try await show(id)

        #expect(try heads(id)[3] == "Lina")
        #expect(try voices(id)[3...4] == [.number(3), .number(3)])
        #expect(model.voiceEditing(of: id)?.state == .writable)
    }

    @Test func aTurnOpenedOnAnOlderTranscriptIsNotGiven() async throws {
        let id = try await opened()

        #expect(model.give(3, of: id, to: .number(2), madeOn: created.addingTimeInterval(-60)) == nil)
        #expect(try voices(id)[3] == .number(1))
        #expect(model.give(3, of: id, to: .number(2), madeOn: created) == .number(2))
    }

    @Test func aHeadRemovedBeforeAGivenTurnStillPassesToTheNextParagraph() async throws {
        let id = try await opened()
        model.correct(3, of: id, to: "")
        #expect(try layout(id).passages[3].isRemoved)

        model.give(5, of: id, to: .number(1))

        let passages = try layout(id).passages
        #expect(passages[4].hasHead)
        #expect(passages[5].continues)
        #expect(try heads(id) == [voice(1), localized("Me"), voice(2), voice(1)])
    }

    @Test func aSecondParagraphWithoutAVoiceStaysInItsTurnWhenAnotherIsGiven() throws {
        let transcript = Transcript(
            createdAt: created, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
            timing: .segment,
            segments: [
                Segment(start: 0, end: 2, track: .system, speaker: "speaker_1", text: "Bonjour."),
                Segment(start: 9, end: 11, text: "Une note.\nSa suite."),
                Segment(start: 20, end: 22, track: .system, speaker: "speaker_2", text: "Au revoir."),
            ])
        let edits = Edits(transcriptCreatedAt: created).giving([2], of: transcript, to: camille)

        let passages = TranscriptText(transcript, edits: edits).layout.passages

        #expect(passages.map(\.continues) == [false, false, true, false])
        #expect(passages[3].voice == .number(1))
    }
}
