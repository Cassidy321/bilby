import AppKit
import BilbyCore
import BilbyEngines
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyUI

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct DepartureTests {
    nonisolated private static let answer = #"{"text":"Hello","segments":[{"start":0,"end":1,"text":"Hello"}]}"#

    private let folder = Scratch.folder.appending(path: "departure")
    private let store: MeetingStore
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let host = FakeDepartureHost()
    private let departure: Departure

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = MeetingStore(root: folder.appending(path: "Meetings"))
        let client = EngineClient(session: StubProtocol.session())
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            tester: EngineTester(client: client, workFolder: folder),
            defaults: try Scratch.defaults())
        model = try Self.makeModel(engines: engines, store: store, client: client, folder: folder)
        departure = Departure(meetings: model, recording: RecordingModel(meetings: model), host: host)
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private static func makeModel(
        engines: EnginesModel, store: MeetingStore, client: EngineClient, folder: URL
    ) throws -> MeetingsModel {
        MeetingsModel(
            engines: engines,
            transcriber: Transcriber(store: store, client: client, workFolder: folder.appending(path: "upload")),
            notices: try .fake(), defaults: try Scratch.defaults()
        ) { _, _ in }
    }

    private enum Server {
        case answersOnceReleased
        case refusesOnceReleased
        case silent
    }

    private func addEngine(_ server: Server) {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        if server != .silent { StubProtocol.hold(host: host) }
        StubProtocol.register(host: host) { _ in
            switch server {
            case .answersOnceReleased: (200, [:], Data(Self.answer.utf8))
            case .refusesOnceReleased: (401, [:], Data())
            case .silent: nil
            }
        }
        engines.add(
            Engine(name: "Mini", accountID: account.id, model: "voxtral"), account: account, key: "key",
            testing: false)
    }

    private func releaseTheServer() throws {
        let engine = try #require(engines.defaultEngine)
        StubProtocol.release(host: try #require(engines.account(for: engine)).host)
    }

    private func startTranscribing(_ server: Server, files: [String] = ["a.wav"]) async throws -> [UUID] {
        addEngine(server)
        await model.load()
        let ids = model.importFiles(try files.map { try audio($0) })
        try await wait { ids.allSatisfy { model.jobs[$0]?.isImporting == false } }
        return ids
    }

    @Test func quittingWithNothingRunningQuitsAtOnce() async throws {
        await model.load()

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateNow)
        #expect(host.questions.isEmpty)
    }

    @Test func quittingDuringATranscriptionAsksOnce() async throws {
        _ = try await startTranscribing(.silent, files: ["a.wav", "b.wav"])

        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateCancel)

        #expect(host.questions == [QuitQuestion(jobs: 2, importing: 0)])
        host.reply(.stay)
        #expect(departure.state == .idle)
        #expect(model.jobs.count == 2)
    }

    @Test func quittingNowStopsEverythingAndKeepsTheAudio() async throws {
        let id = try #require(try await startTranscribing(.silent).first)
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.quitNow)

        #expect(model.jobs.isEmpty)
        #expect(host.terminations == 1)
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateNow)
        #expect(FileManager.default.fileExists(atPath: store.audioURL(for: id).path))
    }

    @Test func quittingWhenDoneHidesBilbyThenQuitsOnceTheTranscriptIsSaved() async throws {
        let id = try #require(try await startTranscribing(.answersOnceReleased).first)
        _ = departure.shouldTerminate(isSystemQuit: false)

        host.reply(.quitWhenDone)
        #expect(host.hidings == 1)
        #expect(host.terminations == 0)
        try releaseTheServer()
        try await wait { host.terminations == 1 }

        #expect(try await store.meetings().first { $0.id == id }?.transcription.state == .done)
        #expect(departure.shouldTerminate(isSystemQuit: false) == .terminateNow)
    }

    @Test func comingBackBeforeTheEndCancelsTheDeparture() async throws {
        _ = try await startTranscribing(.answersOnceReleased)
        _ = departure.shouldTerminate(isSystemQuit: false)
        host.reply(.quitWhenDone)

        departure.cameBack()
        try releaseTheServer()
        try await wait { model.jobs.isEmpty }
        await model.notices.waitForPosts()

        #expect(host.terminations == 0)
        #expect(departure.state == .idle)
    }

    @Test func whenEverythingEndsWhileAskingBilbyQuits() async throws {
        _ = try await startTranscribing(.answersOnceReleased)
        _ = departure.shouldTerminate(isSystemQuit: false)

        try releaseTheServer()
        try await wait { host.terminations == 1 }

        #expect(host.dismissals == 1)
    }

    @Test func aFailureWhileAskingKeepsBilbyOpenOnIt() async throws {
        let id = try #require(try await startTranscribing(.refusesOnceReleased).first)
        model.selectedID = nil
        _ = departure.shouldTerminate(isSystemQuit: false)

        try releaseTheServer()
        try await wait { model.jobs.isEmpty }
        await model.notices.waitForPosts()

        #expect(host.dismissals == 1)
        #expect(host.terminations == 0)
        #expect(model.selectedID == id)
        #expect(departure.state == .idle)
    }

    @Test func aFailureAfterQuittingWhenDoneIsShownAtTheNextLaunch() async throws {
        await model.load()
        let newer = model.importFiles([try audio("newer.wav")], at: .now.addingTimeInterval(3600))[0]
        try await wait { model.jobs.isEmpty }
        let failing = try #require(try await startTranscribing(.refusesOnceReleased).first)
        _ = departure.shouldTerminate(isSystemQuit: false)
        host.reply(.quitWhenDone)

        try releaseTheServer()
        try await wait { host.terminations == 1 }

        let next = try Self.makeModel(
            engines: engines, store: store, client: EngineClient(session: StubProtocol.session()), folder: folder)
        await next.load()
        #expect(next.meetings.first?.id == newer)
        #expect(next.selectedID == failing)
        #expect(next.selected?.transcription.state == .failed)
    }

    @Test func theMacShuttingDownNeverWaits() async throws {
        _ = try await startTranscribing(.silent)
        _ = departure.shouldTerminate(isSystemQuit: false)

        #expect(departure.shouldTerminate(isSystemQuit: true) == .terminateNow)

        #expect(model.jobs.isEmpty)
        #expect(host.dismissals == 1)
        #expect(host.terminations == 0)
    }

    @Test func aShutDownIsToldApartFromAQuit() {
        let quit = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        #expect(!BilbyAppDelegate.comesFromTheSystem(quit))
        #expect(!BilbyAppDelegate.comesFromTheSystem(nil))

        quit.setAttribute(
            NSAppleEventDescriptor(enumCode: OSType(kAEShutDown)), forKeyword: AEKeyword(kAEQuitReason))
        #expect(BilbyAppDelegate.comesFromTheSystem(quit))
    }

    @Test func closingTheWindowKeepsBilbyRunningOnlyWhileItWorks() async throws {
        let app = BilbyAppDelegate(meetings: model, recording: RecordingModel(meetings: model))
        await model.load()
        #expect(app.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))

        _ = try await startTranscribing(.silent)

        #expect(!app.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    @Test(
        arguments: [
            (1, 0, "Quit during the transcription?", "If you quit now, the audio is kept and you can start it again."),
            (
                2, 0, "Quit during \(2) transcriptions?",
                "If you quit now, the audio is kept and you can start them again."
            ),
            (
                1, 1, "Quit during the transcription?",
                "If you quit now, the import in progress will have to be done again."
            ),
            (
                3, 2, "Quit during \(3) transcriptions?",
                "If you quit now, the imports in progress will have to be done again."
            ),
        ] as [(Int, Int, String.LocalizationValue, String.LocalizationValue)])
    func theQuestionSaysWhatIsLost(
        jobs: Int, importing: Int, title: String.LocalizationValue, ending: String.LocalizationValue
    ) {
        let question = QuitQuestion(jobs: jobs, importing: importing)
        #expect(question.title == localized(title))
        #expect(question.message.hasSuffix(localized(ending)))
    }

    @Test func anImportThatFailsAfterQuittingWhenDoneKeepsBilbyOpen() async throws {
        await model.load()
        let broken = TestAudio.temporaryURL("broken.m4a")
        try Data("not audio".utf8).write(to: broken)

        model.importFiles([broken])
        _ = departure.shouldTerminate(isSystemQuit: false)
        host.reply(.quitWhenDone)
        try await wait { model.jobs.isEmpty }
        await model.notices.waitForPosts()
        try await Task.sleep(for: .milliseconds(100))

        #expect(host.terminations == 0)
        #expect(host.showings == 1)
        #expect(model.refusedImports.count == 1)
        #expect(departure.state == .idle)
    }

    @Test func withoutAWindowTheQuestionBringsBilbyBackInsteadOfBlockingIt() async throws {
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        var shown: NSWindow?
        var broughtBack = 0
        var presented: [NSWindow] = []
        let alert = QuitAlert(
            shownWindow: { shown },
            bringBack: {
                broughtBack += 1
                Task { shown = window }
            },
            present: { _, parent, _ in presented.append(parent) })

        alert.ask(QuitQuestion(jobs: 1, importing: 0)) { _ in }
        try await wait { !presented.isEmpty }

        #expect(broughtBack == 1)
        #expect(presented == [window])
    }

    @Test func continuingTheRecordingIsTheDefaultAnswer() throws {
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        var shown: NSAlert?
        var finish: ((NSApplication.ModalResponse) -> Void)?
        var answers: [Departure.Answer] = []
        let quitAlert = QuitAlert(
            shownWindow: { window }, bringBack: {},
            present: { alert, _, handler in
                shown = alert
                finish = handler
            })
        let question = QuitQuestion(recordedFor: 724, isInCall: true)

        quitAlert.ask(question) { answers.append($0) }
        let alert = try #require(shown)
        #expect(alert.buttons.map(\.title) == question.choices.map(\.title))
        #expect(alert.buttons.first?.keyEquivalent == "\r")
        finish?(.alertFirstButtonReturn)

        quitAlert.ask(question) { answers.append($0) }
        finish?(.alertSecondButtonReturn)
        quitAlert.ask(question) { answers.append($0) }
        finish?(.abort)

        #expect(answers == [.stay, .stopAndQuit, .stay])
    }

    @Test func aQuestionWaitsUntilThePreviousOneIsGone() async throws {
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        var front: NSWindow = window
        var parents: [NSWindow] = []
        var finish: ((NSApplication.ModalResponse) -> Void)?
        let quitAlert = QuitAlert(
            shownWindow: { front }, bringBack: {},
            present: { alert, parent, handler in
                parents.append(parent)
                front = alert.window
                finish = handler
            })

        quitAlert.ask(QuitQuestion(recordedFor: 724, isInCall: true)) { _ in }
        finish?(.alertSecondButtonReturn)
        quitAlert.ask(QuitQuestion(jobs: 1, importing: 0)) { _ in }
        #expect(parents == [window])

        front = window
        try await wait { parents.count == 2 }
        #expect(parents == [window, window])
    }

    @Test func theRecordingCommandsWaitForTheAnswer() async throws {
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        let navigation = AppNavigation()
        var finish: ((NSApplication.ModalResponse) -> Void)?
        let quitAlert = QuitAlert(
            shownWindow: { window }, bringBack: {}, isAsking: { navigation.isAskingToQuit = $0 },
            present: { _, _, handler in finish = handler })

        quitAlert.ask(QuitQuestion(recordedFor: 724, isInCall: true)) { _ in }
        #expect(!navigation.acceptsCommands)
        finish?(.alertFirstButtonReturn)
        #expect(navigation.acceptsCommands)

        quitAlert.ask(QuitQuestion(recordedFor: 724, isInCall: true)) { _ in }
        quitAlert.dismissQuestion()
        #expect(navigation.acceptsCommands)
    }
}
