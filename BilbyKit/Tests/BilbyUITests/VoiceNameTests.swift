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
struct VoiceNameTests {
    nonisolated private static let answer =
        #"{"text":"Hello Salut","segments":[{"start":0,"end":1,"text":"Hello","speaker":"speaker_0"},{"start":1,"end":2,"text":"Salut","speaker":"speaker_1"}]}"#

    private let folder = Scratch.folder.appending(path: "names")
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

    private enum Server {
        case answers
        case silent
        case status(Int)
    }

    private func addEngine(_ server: Server = .answers) -> Engine {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        set(host, to: server)
        return engines.add(
            Engine(name: "Mini", accountID: account.id, model: "voxtral"), account: account, key: "key", testing: false)
    }

    private func set(_ host: String, to server: Server) {
        StubProtocol.register(host: host) { _ in
            switch server {
            case .answers: (200, [:], Data(Self.answer.utf8))
            case .silent: nil
            case .status(let status): (status, [:], Data("busy".utf8))
            }
        }
    }

    private func host(of engine: Engine) -> String { engines.account(for: engine)?.host ?? "" }

    private func call(timing: Timing = .segment) -> [Segment] {
        [
            Segment(start: 0, end: 2, track: .system, speaker: "speaker_1", text: "Bonjour à tous."),
            Segment(start: 2, end: 4, track: .microphone, text: "Oui, bonjour."),
            Segment(start: 5, end: 7, track: .system, speaker: "speaker_2", text: "Parfait."),
            Segment(start: 8, end: 10, track: .system, speaker: "speaker_1", text: "On commence."),
            Segment(start: 11, end: 13, track: .system, speaker: "speaker_2", text: "D’accord."),
        ]
    }

    private var camille: VoiceLabel { VoiceLabel(track: .system, speaker: "speaker_1") }

    @discardableResult
    private func stored(
        _ title: String = "Appel", segments: [Segment]? = nil, timing: Timing = .segment, edits: Edits? = nil,
        at date: Date? = nil
    ) async throws -> UUID {
        let date = date ?? created
        var meeting = Meeting(title: title, createdAt: date, origin: Origin(kind: .recorded), duration: 60)
        let transcript = Transcript(
            createdAt: date, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
            timing: timing, segments: segments ?? call())
        meeting.transcription = TranscriptionStatus(
            state: .done,
            result: TranscriptionResult(
                engine: transcript.engine, timing: timing, finishedAt: date, elapsed: 1))
        try await store.create(meeting)
        try await store.saveTranscript(transcript, responses: [], for: meeting.id)
        if let edits { try await store.save(edits, for: meeting.id, settingAside: false) }
        return meeting.id
    }

    private func show(_ id: UUID) async throws {
        model.open(id)
        await model.read(try #require(model.meeting(id)))
    }

    private func opened(edits: Edits? = nil) async throws -> UUID {
        let id = try await stored(edits: edits)
        await model.load()
        try await show(id)
        return id
    }

    private func screen(_ id: UUID) -> String {
        model.text(of: id)?.layout.text.string ?? ""
    }

    private func heads(_ id: UUID) -> [String] {
        guard let layout = model.text(of: id)?.layout else { return [] }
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

    private func voice(_ number: Int) -> String { localized("Voice \(number)") }

    @Test func aNameChangesTheVoiceInTheWholeMeetingAndIsWritten() async throws {
        let id = try await opened()

        model.name(.number(1), of: id, as: "  Camille ")

        #expect(heads(id) == ["Camille", localized("Me"), voice(2), "Camille", voice(2)])
        #expect(!screen(id).contains(voice(1)))
        #expect(said.withLock { $0 }.last == localized("\(voice(1)) is now \("Camille"), \(2) passages"))
        #expect(try await onDisk(id)?.name(of: camille) == "Camille")
        model.copyTranscript(of: id)
        #expect(model.pasteboard.string(forType: .string)?.hasPrefix("Camille · 0:00\nBonjour à tous.") == true)
        let layout = try #require(model.text(of: id)?.layout)
        #expect(layout.turns.map { $0.label(layout.names) }.first?.hasPrefix("Camille") == true)
    }

    @Test func emptyingTheFieldGivesBackTheVoiceNumber() async throws {
        let id = try await opened(edits: Edits(transcriptCreatedAt: created).naming(camille, "Camille"))
        #expect(heads(id).first == "Camille")

        model.name(.number(1), of: id, as: "")

        #expect(heads(id).first == voice(1))
        #expect(try await onDisk(id) == Edits(transcriptCreatedAt: created))
    }

    @Test func meAndTheCallAreNamedLikeAnyVoice() async throws {
        let single = try await stored(
            "Sans voix", segments: [Segment(start: 0, end: 2, track: .system, text: "Bonjour.")],
            at: created.addingTimeInterval(10))
        let id = try await opened()
        model.name(.me, of: id, as: "Alix")
        #expect(heads(id)[1] == "Alix")

        try await show(single)
        model.name(.call, of: single, as: "Client")
        #expect(heads(single) == ["Client"])
        #expect(try await onDisk(single)?.name(of: VoiceLabel(track: .system, speaker: nil)) == "Client")
    }

    @Test func withoutTimesOrVoicesThereIsNothingToName() async throws {
        let untimed = try await stored(segments: [Segment(speaker: "speaker_1", text: "Bonjour.")], timing: .none)
        let voiceless = try await stored(
            "Sans voix", segments: [Segment(start: 0, end: 1, text: "Bonjour.")], at: created.addingTimeInterval(5))
        await model.load()

        try await show(untimed)
        #expect(!model.canName(untimed))
        try await show(voiceless)
        #expect(!model.canName(voiceless))
        #expect(model.text(of: voiceless)?.layout.heads.isEmpty == true)
    }

    @Test func aRenamedTextIsTheTextBuiltWithItsNames() async throws {
        let words = call().enumerated().map { index, segment in
            var timed = segment
            let start = segment.start ?? 0
            timed.words = segment.text.split(separator: " ").enumerated().map { place, word in
                Word(start: start + Double(place) * 0.3, end: start + Double(place) * 0.3 + 0.2, text: String(word))
            }
            return index == 2 ? segment : timed
        }
        let transcript = Transcript(
            createdAt: created, engine: EngineReference(name: "M", baseURL: URL(filePath: "/"), model: "m"),
            timing: .word, segments: words)
        let labels = Passage.labels(of: transcript)
        var edits = Edits(transcriptCreatedAt: created)
        var shown = TranscriptText(transcript)
        for (voice, name) in [
            (Voice.number(1), "Camille Dupont-Lefèvre"), (.me, "A"), (.number(2), "Idriss"), (.number(1), ""),
            (.me, "Alix 👋"), (.number(2), "I"),
        ] {
            edits = edits.naming(try #require(labels[voice]), name)
            shown = shown.renamed(VoiceNames(edits, labels: labels))
            let built = TranscriptText(transcript, edits: edits).layout
            #expect(shown.layout.text.string == built.text.string)
            #expect(shown.layout.places == built.places)
            #expect(shown.layout.turns == built.turns)
            #expect(shown.layout.heads == built.heads)
            #expect(shown.layout.timeline.sentences == built.timeline.sentences)
        }
    }

    @Test func theNameHintIsOnlyBesideTheFirstTurnOfANumberedVoiceWithoutAName() async throws {
        let id = try await opened()
        let layout = try #require(model.text(of: id)?.layout)

        #expect(layout.hintedHeads.map(\.voice) == [.number(1), .number(2)])
        #expect(
            layout.hintedHeads.map(\.line.location) == [layout.heads[0].line.location, layout.heads[2].line.location])
        model.name(.number(2), of: id, as: "Idriss")
        #expect(model.text(of: id)?.layout.hintedHeads.map(\.voice) == [.number(1)])
    }

    @Test func namesAreLockedDuringATranscriptionAndInADeletedMeeting() async throws {
        let engine = addEngine(.silent)
        let id = try await opened()
        #expect(model.canName(id))

        model.transcribe([id], with: engine)
        #expect(!model.canName(id))
        model.name(.number(1), of: id, as: "Camille")
        #expect(heads(id).first == voice(1))
        model.cancel(id)
        #expect(model.canName(id))

        model.moveToTrash(id)
        #expect(!model.canName(id))
    }

    private func undoable(_ action: () -> Void) {
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }

    @Test func undoAndRedoBringANameBackEvenFromAnotherMeeting() async throws {
        model.undoManager = undo
        let other = try await stored("Autre", at: created.addingTimeInterval(30))
        let id = try await opened()
        undoable { model.name(.number(1), of: id, as: "Camille") }
        undoable { model.name(.number(2), of: id, as: "Idriss") }
        #expect(undo.undoActionName == localized("Voice Name"))

        undo.undo()
        #expect(heads(id)[2] == voice(2))
        try await show(other)
        undo.undo()
        #expect(try await onDisk(id) == Edits(transcriptCreatedAt: created))
        undo.redo()
        #expect(try await onDisk(id)?.name(of: camille) == "Camille")
        try await show(id)
        #expect(heads(id).first == "Camille")
        undo.redo()
        #expect(heads(id)[2] == "Idriss")
    }

    private func blockWriting(_ id: UUID) throws {
        try FileManager.default.createDirectory(
            at: store.url(of: MeetingStore.editsFile, for: id), withIntermediateDirectories: false)
    }

    private func lockFolder(of id: UUID, _ isLocked: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: isLocked ? 0o555 : 0o755], ofItemAtPath: store.folder(for: id).path)
    }

    @Test func aNameThatCannotBeWrittenStaysOnScreenUntilTryAgain() async throws {
        let other = try await stored("Autre", at: created.addingTimeInterval(30))
        let id = try await opened()
        try lockFolder(of: id, true)
        defer { try? lockFolder(of: id, false) }

        model.name(.number(1), of: id, as: "Camille")
        await model.diskWorkDone(for: id)

        #expect(model.namesNotSaved[id] != nil)
        #expect(said.withLock { $0 }.last == model.namesNotSaved[id])
        #expect(heads(id).first == "Camille")
        try await show(other)
        try await show(id)
        #expect(heads(id).first == "Camille")
        model.name(.number(2), of: id, as: "Idriss")
        try lockFolder(of: id, false)
        model.retryNames(of: id)
        let saved = try await onDisk(id)
        #expect(saved?.name(of: camille) == "Camille")
        #expect(saved?.name(of: VoiceLabel(track: .system, speaker: "speaker_2")) == "Idriss")
        #expect(model.namesNotSaved[id] == nil)
        #expect(!model.hasUnsavedNames)
    }

    @Test func aMeetingWhoseNamesCannotBeSavedIsNotDeleted() async throws {
        let id = try await opened()
        try blockWriting(id)
        model.name(.number(1), of: id, as: "Camille")
        await model.diskWorkDone(for: id)

        model.moveToTrash(id)
        await model.diskWorkDone(for: id)

        #expect(model.meeting(id) != nil)
        #expect(model.failure != nil)
        #expect(FileManager.default.fileExists(atPath: store.folder(for: id).path))
    }

    @Test func aMeetingIsDeletedAfterItsNamesAreWritten() async throws {
        let id = try await opened()
        model.name(.number(1), of: id, as: "Camille")

        model.moveToTrash(id)
        await model.diskWorkDone(for: id)

        let deleted = store.deletedFolder(for: id).appending(path: MeetingStore.editsFile)
        #expect(
            try BilbyJSON.decoder().decode(Edits.self, from: Data(contentsOf: deleted)).name(of: camille) == "Camille")
    }

    @Test func namesThatDoNotFitShowTheEngineTextAndAreSetAsideAtTheNextName() async throws {
        let id = try await stored()
        try Data("abîmé".utf8).write(to: store.url(of: MeetingStore.editsFile, for: id))
        await model.load()
        try await show(id)

        #expect(model.voiceEditing(of: id)?.state == .setAside)
        #expect(heads(id).first == voice(1))
        #expect(model.canName(id))

        model.name(.number(1), of: id, as: "Camille")

        #expect(try await onDisk(id)?.name(of: camille) == "Camille")
        #expect(try String(contentsOf: store.url(of: "edits.old.json", for: id), encoding: .utf8) == "abîmé")
        #expect(model.voiceEditing(of: id)?.state == .writable)
    }

    @Test func namesFromANewerBilbyOrUnreadableNowBlockNamingAndTranscribingAgain() async throws {
        addEngine()
        let newer = try await stored()
        try Data(#"{"formatVersion":2}"#.utf8).write(to: store.url(of: MeetingStore.editsFile, for: newer))
        let unreadable = try await stored("Autre", at: created.addingTimeInterval(30))
        try await store.save(
            Edits(transcriptCreatedAt: created.addingTimeInterval(30)), for: unreadable, settingAside: false)
        let file = store.url(of: MeetingStore.editsFile, for: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        await model.load()

        for id in [newer, unreadable] {
            let meeting = try #require(model.meeting(id))
            #expect(!model.canRetranscribe(meeting))
            try await show(id)
            #expect(!model.canName(id))
            #expect(!model.canRetranscribe(meeting))
        }
        #expect(model.voiceEditing(of: newer)?.state == nil)
        try await show(newer)
        #expect(model.voiceEditing(of: newer)?.state == .newer)
    }

    @Test func otherMeetingsNamesAreReadAfterTheListAndSuggestedAfterThisMeetingsOnes() async throws {
        try await stored(
            "Lundi",
            edits: Edits(transcriptCreatedAt: created).naming(camille, "Lina").naming(.microphone, "Alix")
                .naming(VoiceLabel(track: .system, speaker: "speaker_2"), "Camille"))
        try await stored(
            "Mardi", edits: Edits(transcriptCreatedAt: created.addingTimeInterval(60)).naming(camille, "Salomé"),
            at: created.addingTimeInterval(60))
        let id = try await stored(
            "Mercredi", edits: Edits(transcriptCreatedAt: created.addingTimeInterval(90)).naming(camille, "Camille"),
            at: created.addingTimeInterval(90))
        await model.load()
        try await show(id)

        #expect(
            model.suggestedNames(for: .number(2), of: id, typed: "").map(\.name) == [
                "Camille", "Salomé", "Lina", "Alix",
            ])
        #expect(model.suggestedNames(for: .number(2), of: id, typed: "").map(\.isHere) == [true, false, false, false])
        #expect(model.suggestedNames(for: .number(2), of: id, typed: "SAL").map(\.name) == ["Salomé"])
        #expect(model.suggestedNames(for: .number(2), of: id, typed: "salome").map(\.name) == ["Salomé"])
        #expect(model.suggestedNames(for: .number(2), of: id, typed: "Salomé").isEmpty)
        #expect(model.suggestedNames(for: .number(1), of: id, typed: "Camille").isEmpty)
        #expect(model.suggestedNames(for: .number(1), of: id, typed: "").map(\.name) == ["Salomé", "Lina", "Alix"])
    }

    @Test func atMostFourNamesAreSuggested() async throws {
        for (index, name) in ["Ana", "Ben", "Chloé", "Dan", "Eli"].enumerated() {
            let date = created.addingTimeInterval(Double(index) * 10)
            try await stored(name, edits: Edits(transcriptCreatedAt: date).naming(camille, name), at: date)
        }
        let id = try await stored(at: created.addingTimeInterval(100))
        await model.load()
        try await show(id)

        #expect(model.suggestedNames(for: .number(1), of: id, typed: "").count == 4)
    }

    private func transcribed(by engine: Engine) async throws -> UUID {
        await model.load()
        let id = model.importFiles([try audio("appel.wav", seconds: 2)])[0]
        try await wait { model.jobs.isEmpty }
        try await show(id)
        return id
    }

    @Test func transcribingAgainAsksBeforeLosingTheNamesAndOnlyTheMicrophoneKeepsItsName() async throws {
        let engine = addEngine()
        let id = try await transcribed(by: engine)
        model.name(.number(1), of: id, as: "Camille")
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.jobs.isEmpty)
        model.keepNames()
        navigation.cancelDialog()
        #expect(model.jobs.isEmpty)

        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)
        #expect(model.jobs[id] != nil)
        try await wait { model.jobs.isEmpty }
        try await show(id)
        #expect(heads(id).first == voice(1))
        let transcript = try #require(try await store.transcript(for: id))
        #expect(
            await store.edits(for: id, fitting: transcript) == .edits(Edits(transcriptCreatedAt: transcript.createdAt)))
    }

    @Test func aFailedAttemptAsksAgainAndSoDoesALowerUploadLimit() async throws {
        let engine = addEngine()
        let id = try await transcribed(by: engine)
        model.name(.number(1), of: id, as: "Camille")
        set(host(of: engine), to: .status(500))
        let navigation = AppNavigation()
        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.transcription.state == .failed)

        model.perform(.retry, on: id, navigation: navigation)
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.jobs.isEmpty)
        navigation.cancelDialog()
        model.perform(.limitAndRetry(12_000_000), on: id, navigation: navigation)
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.jobs.isEmpty)
    }

    @Test func aMicrophoneNameAloneDoesNotAskUnlessTheEngineGivesNoTimes() async throws {
        let id = try await opened(edits: Edits(transcriptCreatedAt: created).naming(.microphone, "Alix"))

        #expect(model.risksNames(id, lacksTimes: false) == false)
        #expect(model.risksNames(id, lacksTimes: true) == true)
        model.name(.number(2), of: id, as: "Idriss")
        #expect(model.risksNames(id, lacksTimes: false) == true)
    }

    @Test func aNewKeySkipsTheMeetingsThatWouldLoseNames() async throws {
        let engine = addEngine()
        let id = try await transcribed(by: engine)
        model.name(.number(1), of: id, as: "Camille")
        set(host(of: engine), to: .status(401))
        let navigation = AppNavigation()
        model.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        model.loseNames(of: id)
        try await wait { model.jobs.isEmpty }
        #expect(model.meeting(id)?.transcription.error == .unauthorized)

        #expect(model.waitingForKey(of: engine).isEmpty)
        set(host(of: engine), to: .answers)
        model.saveKey("new-key", andRetryWith: engine)
        #expect(model.jobs.isEmpty)
    }

    @Test func quittingWaitsForTheNamesAndTheTypedName() async throws {
        let host = FakeDepartureHost()
        let departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)
        let id = try await opened()
        model.endTyping = { [model] in model.name(.number(1), of: id, as: "Camille") }

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        try await wait { host.terminations == 1 }
        #expect(try await onDisk(id)?.name(of: camille) == "Camille")
    }

    @Test func aNameThatCannotBeSavedKeepsBilbyOpenButNotALogOut() async throws {
        let host = FakeDepartureHost()
        let departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)
        let id = try await opened()
        try blockWriting(id)
        model.name(.number(1), of: id, as: "Camille")
        await model.diskWorkDone(for: id)

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        try await wait { model.failure != nil }
        #expect(host.terminations == 0)
        #expect(host.showings == 1)
        #expect(departure.state == .idle)

        #expect(departure.shouldTerminate(isSystemQuit: true) == .terminateLater)
        try await wait { host.finishedTerminations == [true] }
    }

    @Test func aFirstEngineAddedAsksBeforeLosingNamesThenWaitsForIt() async throws {
        let id = try await opened(edits: Edits(transcriptCreatedAt: created).naming(camille, "Camille"))
        await engines.load()
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)
        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.afterLosingNames?.microphoneName == nil)
        navigation.finishDialog()
        model.loseNames(of: id)

        #expect(navigation.dialog == .addEngine)
        #expect(navigation.meetingsAwaitingEngine == [id])
    }

    @Test func theQuestionSaysWhenYourOwnVoiceKeepsItsName() async throws {
        addEngine()
        let id = try await opened(
            edits: Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(.microphone, "Alix"))
        let navigation = AppNavigation()

        model.retranscribe(id, navigation: navigation)

        #expect(navigation.dialog == .loseVoiceNames(id))
        #expect(model.afterLosingNames?.microphoneName == "Alix")
    }

    @Test func theNamesOfDeletedMeetingsAreReadToo() async throws {
        let id = try await stored(edits: Edits(transcriptCreatedAt: created).naming(camille, "Camille"))
        try await store.moveToTrash(id, at: created)

        await model.load()

        #expect(model.writtenEdits[id] == .edits(Edits(transcriptCreatedAt: created).naming(camille, "Camille")))
    }

    @Test func thePlayerTipAndTheStepAnnouncementSayTheName() async throws {
        let id = try await opened()
        model.name(.number(1), of: id, as: "Camille")

        let tip = PlaybackText.tip(at: 1, in: model.text(of: id), gaps: RecordingGaps())
        #expect(tip.hasSuffix("Camille"))
        let passage = try #require(model.text(of: id)?.passages.first)
        #expect(passage.spokenHead(try #require(model.text(of: id)).names).hasPrefix("Camille"))
    }

    @Test func noTranscriptionStartsOnNamesWithoutAYes() async throws {
        let engine = addEngine(.silent)
        let id = try await opened(edits: Edits(transcriptCreatedAt: created).naming(camille, "Camille"))

        model.transcribe([id], with: engine)
        #expect(model.jobs.isEmpty)

        model.retranscribe(id, navigation: AppNavigation())
        model.loseNames(of: id)
        #expect(model.jobs[id] != nil)
        model.cancel(id)
        model.transcribe([id], with: engine)
        #expect(model.jobs.isEmpty)
    }

    @Test func aNameThatIsNotSavedSaysWhyInWords() {
        #expect(
            MeetingsModel.notSaved(CocoaError(.fileWriteOutOfSpace))
                == localized("Voice names not saved: your Mac is out of space."))
        #expect(
            MeetingsModel.notSaved(CocoaError(.fileWriteNoPermission))
                == localized("Voice names not saved: Bilby can’t write to the meeting’s folder."))
    }

    @Test func namesWhoseMeetingChangedOnDiskAreDroppedSoNothingIsHeldBack() async throws {
        let id = try await opened()
        try FileManager.default.removeItem(at: store.url(of: MeetingStore.transcriptFile, for: id))

        model.name(.number(1), of: id, as: "Camille")
        await model.diskWorkDone(for: id)

        #expect(!model.hasUnsavedNames)
        #expect(model.namesNotSaved[id] == nil)
    }

    @Test func namesThatCouldNotBeSavedAreLostByANewTranscriptionSoItAsks() async throws {
        let id = try await opened()
        try lockFolder(of: id, true)
        defer { try? lockFolder(of: id, false) }

        model.name(.me, of: id, as: "Alix")
        await model.diskWorkDone(for: id)

        #expect(model.risksNames(id, lacksTimes: false) == true)
    }

}
