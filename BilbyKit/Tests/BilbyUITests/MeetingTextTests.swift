import BilbyCore
import BilbyEngines
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyUI

@MainActor
@Suite(.scratch)
struct MeetingTextTests {
    private let folder = Scratch.folder.appending(path: "texts")
    private let engines: EnginesModel
    private let model: MeetingsModel
    private let calendar = Calendar.current
    private let now = Date(timeIntervalSince1970: 1_796_997_600)

    init() throws {
        engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            defaults: try Scratch.defaults())
        model = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: MeetingStore(root: folder.appending(path: "Meetings")),
                client: EngineClient(session: StubProtocol.session())),
            notices: try .fake()
        ) { _, _ in }
        Scratch.beforeCleanup { [engines] in await engines.waitForSaves() }
    }

    private func engine(_ name: String, at address: String, limit: Int? = nil) -> Engine {
        let account = Account(name: name, baseURL: URL(string: address) ?? URL(filePath: "/"))
        return engines.add(
            Engine(name: name, accountID: account.id, model: "m", uploadLimit: limit), account: account, key: nil,
            testing: false)
    }

    private func past(_ engine: Engine, finishedAt: Date, elapsed: TimeInterval, duration: TimeInterval)
        -> MeetingsModel.PastTranscription
    {
        let reference = EngineReference(name: engine.name, baseURL: URL(filePath: "/"), model: "m")
        return MeetingsModel.PastTranscription(
            result: TranscriptionResult(engine: reference, timing: .segment, finishedAt: finishedAt, elapsed: elapsed),
            duration: duration)
    }

    private func problem(
        _ failure: TranscriptionFailure, status: Int? = nil, at address: String = "https://api.example.com/v1"
    ) -> TranscriptionProblem {
        let engine = engine("Home", at: address)
        let account = engines.account(for: engine) ?? Account(name: "", baseURL: URL(filePath: "/"))
        return TranscriptionProblem(
            failure, status: status, engine: engine, account: account, uploadSize: 31_200_000, retryDate: nil)
    }

    @Test func aLateServerIsNotAMissingConnection() {
        #expect(problem(.timedOut) != problem(.offline))
        #expect(problem(.timedOut).label == localized("No answer"))
        #expect(problem(.offline).label == localized("Connection lost"))
    }

    @Test func aServerOnTheNetworkIsNamedInsteadOfTheConnection() {
        let problem = problem(.offline, at: "http://192.168.1.40:8000/v1")
        #expect(problem.title == localized("\("Home") isn’t responding (\("192.168.1.40"))"))
        #expect(problem.label == localized("Server not responding"))
    }

    @Test func theErrorCodeIsShownOnlyWhenThereIsOne() {
        #expect(problem(.server, status: 504).title.contains("504"))
        #expect(!problem(.server).title.contains("("))
        #expect(
            problem(.rejected).title
                == localized("Bilby refused the connection to \("api.example.com"): it isn’t secure"))
    }

    @Test func patienceFollowsTheUsualSpeedWithAFloorOfTwoMinutes() {
        let engine = engine("Mini", at: "https://api.example.com/v1")
        let fast = past(engine, finishedAt: now, elapsed: 65, duration: 2_820)
        let slow = past(engine, finishedAt: now, elapsed: 600, duration: 600)

        #expect(MeetingsModel.patience(for: 3_120, past: nil) == 600)
        #expect(abs(MeetingsModel.patience(for: 3_120, past: fast) - 215.7) < 0.1)
        #expect(MeetingsModel.patience(for: 60, past: fast) == 120)
        #expect(MeetingsModel.patience(for: 600, past: slow) == 1_800)
    }

    @Test func historyNamesTheRightMoment() throws {
        let engine = engine("Mini", at: "https://api.example.com/v1")
        let morning = try #require(calendar.date(bySettingHour: 9, minute: 20, second: 0, of: now))
        let afternoon = try #require(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: now))
        let (took, audio) = (Wording.elapsed(65), Wording.audioLength(2_820))
        func history(_ date: Date) -> String {
            MeetingsModel.history(
                past(engine, finishedAt: date, elapsed: 65, duration: 2_820), engine: "Mini", now: afternoon,
                calendar: calendar)
        }

        #expect(history(morning) == localized("This morning, \("Mini") took \(took) for \(audio) of audio."))
        #expect(history(afternoon) == localized("Earlier today, \("Mini") took \(took) for \(audio) of audio."))
        #expect(
            history(morning.addingTimeInterval(-86_400))
                == localized("Yesterday, \("Mini") took \(took) for \(audio) of audio."))
        #expect(history(morning.addingTimeInterval(-5 * 86_400)).contains(Wording.elapsed(65)))
    }

    @Test func aDeletedMeetingSaysWhenItWasDeletedAndHowLongItStays() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10)))
        func line(daysAgo: Int) -> String {
            Wording.deletion(now.addingTimeInterval(Double(-daysAgo) * 86_400), now: now, calendar: utc)
        }

        #expect(line(daysAgo: 0) == "\(localized("Deleted today")) · \(localized("\(30) days left"))")
        #expect(line(daysAgo: 1) == "\(localized("Deleted yesterday")) · \(localized("\(29) days left"))")
        #expect(line(daysAgo: 2) == "\(localized("Deleted \(2) days ago")) · \(localized("\(28) days left"))")
        #expect(line(daysAgo: 29) == "\(localized("Deleted \(29) days ago")) · \(localized("1 day left"))")
        #expect(line(daysAgo: 30) == "\(localized("Deleted \(30) days ago")) · \(localized("last day"))")
    }

    @Test func aDeletedRowIsSpokenWithoutTheMiddleDot() {
        let meeting = Meeting(
            title: "Lundi", createdAt: model.today, origin: .imported("lundi.m4a"), deletedAt: model.today)

        #expect(
            model.spokenDeletion(of: meeting)
                == "Lundi, \(localized("Deleted today")), \(localized("\(30) days left"))")
        #expect(model.deletion(of: meeting) == "\(localized("Deleted today")) · \(localized("\(30) days left"))")
    }

    @Test func lengthsAndPositions() {
        #expect(Wording.counter(0) == "0:00:00")
        #expect(Wording.counter(724) == "0:12:04")
        #expect(Wording.counter(4_342) == "1:12:22")
        #expect(Wording.size(1_999_000_000) == Wording.size(1_900_000_000))
        #expect(Wording.size(212_600_000_000) == localized("\("212") GB"))
        #expect(Wording.size(940_000_000) == localized("\("940") MB"))
        #expect(Wording.audioLength(0.2) == localized("\(1) s"))
        #expect(Wording.audioLength(59.4) == localized("\(59) s"))
        #expect(Wording.audioLength(3_120) == localized("\(52) min"))
        #expect(Wording.audioLength(3_590) == localized("\(1) h"))
        #expect(Wording.audioLength(7_800) == localized("\(2) h \("10") min"))
        #expect(Wording.elapsed(65) == localized("\(1) min \("05")"))
        #expect(Wording.position(3_892) == "1:04:52")
        #expect(Wording.position(65) == "1:05")
    }

    @Test func hoveredFilesAreSortedLikeTheListAndRefusedByType() {
        let folder = URL(filePath: "/tmp")
        let names = ["Appel 10.m4a", "Rapport.pdf", "Appel 2.mp3", "Atelier.mp4", "Dossier"]
        let hover = FileHover(names.map { folder.appending(path: $0) })

        #expect(hover.accepted.map(\.title) == ["Appel 2", "Appel 10", "Atelier"])
        #expect(hover.refused.map(\.name) == ["Rapport.pdf", "Dossier"])
        #expect(hover.refused.map(\.kind) == ["PDF", localized("File")])
    }

    @Test func droppedFilesDimEveryDayButToday() throws {
        let calendar = Calendar.current
        let today = Date.now
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let audio = URL(filePath: "/tmp/a.m4a")
        let document = URL(filePath: "/tmp/r.pdf")

        for hover in [FileHover([audio]), FileHover([audio, document])] {
            #expect(hover.dims(calendar.startOfDay(for: yesterday), today: today))
            #expect(!hover.dims(calendar.startOfDay(for: today), today: today))
        }
        #expect(!FileHover([document]).dims(yesterday, today: today))
    }

    @Test func onlyDeletingShowsDangerInTheMeetingMenu() {
        let meeting = Meeting(title: "A", createdAt: .now, origin: Origin(kind: .recorded))
        let items = MeetingMenu.entries(meetings: model, meeting: meeting, navigation: AppNavigation())
            .compactMap(\.item)

        #expect(items.filter(\.showsDanger).map(\.title) == [localized("Delete")])
    }

    @Test func theInvitationSaysWhereTheAudioGoes() {
        let engine = engine("Mini", at: "http://192.168.1.40:8000/v1")
        let file = URL(filePath: "/tmp/a.m4a")
        let place = engines.account(for: engine).map(AudioRoute.place)

        let one = DropInvitation(FileHover([file]), engine: engine, place: place)
        #expect(one.title == localized("Drop to transcribe with \("Mini")"))
        #expect(one.message == localized("The audio will go to \(localized("\("192.168.1.40"), on your network"))."))

        let mixed = DropInvitation(FileHover([file, URL(filePath: "/tmp/r.pdf")]), engine: nil, place: nil)
        #expect(mixed.title == localized("Drop to import"))
        #expect(mixed.message.hasSuffix(localized("\("r.pdf") will be ignored.")))

        let refused = DropInvitation(FileHover([URL(filePath: "/tmp/r.pdf")]), engine: engine, place: place)
        #expect(refused.title == localized("Bilby can’t read this file"))
    }

    @Test func severalRefusedImportsShareOneAlert() {
        let text = RefusalText([
            RefusedImport(fileName: "a.mov", failure: .noSound), RefusedImport(fileName: "b.mkv", failure: .unreadable),
        ])
        #expect(text.title == localized("\(2) files were not imported"))
        #expect(text.message.split(separator: "\n").count == 2)
    }

    @Test func aMeetingFromANewerBilbyCannotBeTranscribed() throws {
        _ = engine("Mini", at: "https://api.example.com/v1")
        let json =
            #"{"formatVersion":2,"id":"8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47","title":"F","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":9,"transcription":{"state":"none"}}"#
        let meeting = try BilbyJSON.decoder().decode(Meeting.self, from: Data(json.utf8))

        #expect(model.card(for: meeting, now: now)?.action == nil)
        #expect(!model.canTranscribe(meeting))
    }

    @Test func aFailureOfARemovedEngineIsForgotten() {
        _ = engine("Mini", at: "https://api.example.com/v1")
        let meeting = Meeting(
            title: "A", createdAt: now, origin: .imported("a.m4a"), duration: 9,
            transcription: TranscriptionStatus(state: .failed, error: .server, httpStatus: 504, engineID: UUID()))

        #expect(model.card(for: meeting, now: now)?.action == .transcribe)
        #expect(model.rowStatus(of: meeting) == .plain(localized("Not transcribed yet")))
    }

    @Test func dropsOpenTheEngineSheetAloneAndCancellingForgetsTheMeetings() {
        let navigation = AppNavigation()
        navigation.addEngine(toTranscribe: [UUID()])
        #expect(navigation.settings == nil)
        #expect(!navigation.isMainWindowFree)

        navigation.cancelDialog()
        #expect(navigation.isMainWindowFree)
        #expect(navigation.meetingsAwaitingEngine.isEmpty)

        navigation.addEngine()
        #expect(navigation.settings == .engines)
        #expect(navigation.meetingsAwaitingEngine.isEmpty)
    }
}
