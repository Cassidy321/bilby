import Foundation
import Testing

@testable import BilbyCore

struct MeetingFormatTests {
    private let date = Date(timeIntervalSince1970: 1_796_981_400)
    private let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    @Test func meetingUsesTheKeysOfTheADR() throws {
        let id = try #require(UUID(uuidString: "8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47"))
        let engine = try #require(UUID(uuidString: "E2B1D3C4-0000-4000-8000-000000000001"))
        let meeting = Meeting(
            id: id,
            title: "Weekly sync",
            createdAt: date,
            origin: .imported("weekly-sync.mp3"),
            duration: 2537.4,
            transcription: TranscriptionStatus(state: .failed, error: .unauthorized, engineID: engine)
        )
        let json = try #require(String(data: BilbyJSON.encoder().encode(meeting), encoding: .utf8))

        #expect(json.contains("\"formatVersion\" : 1"))
        #expect(json.contains("\"engineId\" : \"E2B1D3C4-0000-4000-8000-000000000001\""))
        #expect(json.contains("\"error\" : \"unauthorized\""))
        #expect(json.contains("\"kind\" : \"imported\""))
        #expect(json.contains("\"createdAt\" : \"2026-12-11T"))
    }

    @Test func readsAMeetingWrittenBeforeTheNewFields() throws {
        let json = """
            {
              "createdAt" : "2026-12-11T09:30:00Z",
              "duration" : 2537.4,
              "formatVersion" : 1,
              "id" : "8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47",
              "origin" : { "fileName" : "weekly-sync.mp3", "kind" : "imported" },
              "title" : "Weekly sync",
              "transcription" : {
                "engineId" : "E2B1D3C4-0000-4000-8000-000000000001", "error" : "unauthorized", "state" : "failed"
              }
            }
            """
        let meeting = try BilbyJSON.decoder().decode(Meeting.self, from: Data(json.utf8))

        #expect(meeting.transcription.error == .unauthorized)
        #expect(meeting.transcription.httpStatus == nil)
        #expect(meeting.transcription.result == nil)
        #expect(meeting.origin.fileSize == nil)
    }

    @Test func theNewFieldsUseTheKeysOfTheADR() throws {
        let engine = EngineReference(
            name: "Voxtral mini", baseURL: try #require(URL(string: "https://api.mistral.ai/v1")), model: "m")
        let meeting = Meeting(
            title: "Weekly sync", createdAt: date, origin: .imported("weekly-sync.mp3", size: 41_000_000),
            transcription: TranscriptionStatus(
                state: .done,
                result: TranscriptionResult(
                    engine: engine, timing: .segment, voices: 3, finishedAt: date, elapsed: 65.2)))
        let data = try BilbyJSON.encoder().encode(meeting)
        let json = try #require(String(data: data, encoding: .utf8))

        for key in [
            "\"fileSize\" : 41000000", "\"elapsed\" : 65.2", "\"voices\" : 3", "\"finishedAt\" : \"2026-12-11T",
        ] {
            #expect(json.contains(key))
        }
        #expect(!json.contains("httpStatus"))
        #expect(try BilbyJSON.decoder().decode(Meeting.self, from: data) == meeting)
    }

    @Test func meetingRoundTrips() throws {
        let meeting = Meeting(title: "Point produit", createdAt: date, origin: .imported("point.m4a"), duration: 12)
        let data = try BilbyJSON.encoder().encode(meeting)
        #expect(try BilbyJSON.decoder().decode(Meeting.self, from: data) == meeting)
    }

    @Test func transcriptWithoutTimesOmitsThem() throws {
        let transcript = Transcript(
            createdAt: date,
            engine: EngineReference(
                name: "Local", baseURL: try #require(URL(string: "http://192.168.1.40:8000/v1")), model: "whisper"),
            timing: .none,
            segments: [Segment(text: "Bonjour.")]
        )
        let json = try #require(String(data: BilbyJSON.encoder().encode(transcript), encoding: .utf8))

        #expect(!json.contains("\"start\""))
        #expect(json.contains("\"timing\" : \"none\""))
        #expect(json.contains("http://192.168.1.40:8000/v1"))
    }

    @Test func readsTheTranscriptOfTheADR() throws {
        let json = """
            {
              "formatVersion": 1,
              "createdAt": "2026-12-11T09:41:12Z",
              "engine": { "name": "Voxtral mini", "baseURL": "https://api.mistral.ai/v1", "model": "voxtral-mini-transcribe-3" },
              "language": "fr",
              "timing": "segment",
              "segments": [
                { "start": 0.0, "end": 4.2, "speaker": "speaker_1", "text": "On commence par le budget." },
                { "start": 4.2, "end": 7.9, "speaker": "speaker_2", "text": "Oui, j'ai les chiffres.",
                  "words": [{ "start": 4.2, "end": 4.5, "text": "Oui" }] }
              ]
            }
            """
        let transcript = try BilbyJSON.decoder().decode(Transcript.self, from: Data(json.utf8))

        #expect(transcript.segments.count == 2)
        #expect(transcript.segments[1].words?.first?.text == "Oui")
        #expect(transcript.text == "On commence par le budget. Oui, j'ai les chiffres.")
    }

    @Test func datesKeepWholeSecondsSoTheyRoundTrip() throws {
        let meeting = Meeting(
            title: "Now", createdAt: Date(timeIntervalSince1970: 1_796_981_400.678), origin: .imported("a.m4a"))
        let data = try BilbyJSON.encoder().encode(meeting)
        #expect(meeting.createdAt == Date(timeIntervalSince1970: 1_796_981_400))
        #expect(try BilbyJSON.decoder().decode(Meeting.self, from: data) == meeting)
    }

    @Test func readsDatesWithOrWithoutFractions() throws {
        let json =
            #"{"formatVersion":1,"id":"8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47","title":"A","createdAt":"2026-12-11T09:30:00.250Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"}}"#
        let meeting = try BilbyJSON.decoder().decode(Meeting.self, from: Data(json.utf8))
        #expect(meeting.createdAt.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) == 0.25)
    }

    @Test func aNewerFormatIsReadOnly() throws {
        let json =
            #"{"formatVersion":2,"id":"8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47","title":"A","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"},"somethingNew":true}"#
        let meeting = try BilbyJSON.decoder().decode(Meeting.self, from: Data(json.utf8))
        #expect(meeting.isReadOnly)
        #expect(!Meeting(title: "B", createdAt: date, origin: .imported("b.m4a")).isReadOnly)
    }

    @Test func writingAlwaysStampsTheCurrentVersion() throws {
        let older =
            #"{"formatVersion":0,"id":"8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47","title":"A","createdAt":"2026-12-11T09:30:00Z","origin":{"kind":"imported"},"duration":0,"transcription":{"state":"none"}}"#
        let meeting = try BilbyJSON.decoder().decode(Meeting.self, from: Data(older.utf8))
        let written = try JSONSerialization.jsonObject(with: BilbyJSON.encoder().encode(meeting)) as? [String: Any]
        #expect(written?["formatVersion"] as? Int == Meeting.currentFormatVersion)

        let olderTranscript =
            #"{"formatVersion":0,"createdAt":"2026-12-11T09:41:12Z","engine":{"name":"E","baseURL":"https://a.test/v1","model":"m"},"timing":"none","segments":[]}"#
        let transcript = try BilbyJSON.decoder().decode(Transcript.self, from: Data(olderTranscript.utf8))
        let writtenTranscript =
            try JSONSerialization.jsonObject(with: BilbyJSON.encoder().encode(transcript)) as? [String: Any]
        #expect(writtenTranscript?["formatVersion"] as? Int == Transcript.currentFormatVersion)
    }

    @Test(arguments: [
        ("entretien-lina-designer.m4a", "Entretien lina designer"),
        ("Point_produit.mp3", "Point produit"),
        ("demo.client.v2.mp4", "Demo client v2"),
        ("---.wav", "---.wav"),
    ])
    func titleFromFileName(fileName: String, title: String) {
        #expect(MeetingTitle.fromFileName(fileName) == title)
    }

    @Test(arguments: [
        ("  Point budget  ", "Point budget"),
        ("Point  budget", "Point  budget"),
        ("Point\nbudget\n", "Point budget"),
        ("Point \n\n budget", "Point budget"),
        ("\t\u{00A0}", ""),
        ("", ""),
    ])
    func typedTitleIsCleaned(typed: String, title: String) {
        #expect(MeetingTitle.cleaned(typed) == title)
    }

    private var result: TranscriptionResult {
        TranscriptionResult(
            engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"), timing: .segment,
            finishedAt: date, elapsed: 3)
    }

    @Test func aNewAttemptKeepsTheTranscriptThatExists() {
        let done = TranscriptionStatus(state: .done, engineID: UUID(), result: result)
        let other = UUID()

        let running = done.replaced(by: TranscriptionStatus(state: .running, engineID: other))
        #expect(running.state == .running)
        #expect(running.engineID == other)
        #expect(running.result == result)

        let failed = running.replaced(by: TranscriptionStatus(state: .failed, error: .server, engineID: other))
        #expect(failed.state == .failed)
        #expect(failed.error == .server)
        #expect(failed.result == result)

        let stopped = failed.replaced(by: TranscriptionStatus(state: .none))
        #expect(stopped.state == .done)
        #expect(stopped.error == nil)
        #expect(stopped.result == result)
        #expect(done.replaced(by: TranscriptionStatus(state: .none)) == done)
    }

    @Test func aNewResultReplacesTheOldOne() {
        let done = TranscriptionStatus(state: .done, result: result)
        var newer = result
        newer.timing = .word

        #expect(done.replaced(by: TranscriptionStatus(state: .done, result: newer)).result == newer)
        #expect(TranscriptionStatus(state: .none).replaced(by: TranscriptionStatus(state: .running)).state == .running)
        #expect(TranscriptionStatus(state: .failed).replaced(by: TranscriptionStatus(state: .none)).state == .none)
    }

    @Test func theDeletionDateIsOptionalAndUsesTheKeyOfTheADR() throws {
        let kept = Meeting(title: "Weekly sync", createdAt: date, origin: .imported("weekly-sync.mp3"))
        let deleted = Meeting(
            title: "Weekly sync", createdAt: date, origin: .imported("weekly-sync.mp3"),
            deletedAt: date.addingTimeInterval(0.6))

        let keptJSON = try #require(String(data: BilbyJSON.encoder().encode(kept), encoding: .utf8))
        let deletedData = try BilbyJSON.encoder().encode(deleted)
        let deletedJSON = try #require(String(data: deletedData, encoding: .utf8))

        #expect(!keptJSON.contains("deletedAt"))
        #expect(deletedJSON.contains("\"deletedAt\" : \"2026-12-11T"))
        #expect(try BilbyJSON.decoder().decode(Meeting.self, from: deletedData) == deleted)
        #expect(deleted.deletedAt == date)
    }

    @Test(arguments: [
        (0, 30, false), (1, 29, false), (2, 28, false), (29, 1, false), (30, 0, false), (31, 0, true), (45, 0, true),
    ])
    func aDeletedMeetingIsKeptThirtyCalendarDays(daysAgo: Int, left: Int, isExpired: Bool) throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 1)))
        let deletedAt = try #require(
            calendar.date(byAdding: DateComponents(day: -daysAgo, hour: 23), to: calendar.startOfDay(for: now)))

        #expect(RecentlyDeleted.daysSince(deletedAt, now: now, calendar: calendar) == daysAgo)
        #expect(RecentlyDeleted.daysLeft(deletedAt, now: now, calendar: calendar) == left)
        #expect(RecentlyDeleted.isExpired(deletedAt, now: now, calendar: calendar) == isExpired)
    }

    @Test func theLastDayIsTheDayBeforeTheMeetingIsErased() throws {
        let deletedAt = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18)))
        let lastDay = RecentlyDeleted.lastDay(deletedAt, calendar: calendar)

        #expect(
            calendar.dateComponents([.year, .month, .day], from: lastDay)
                == DateComponents(year: 2027, month: 1, day: 12))
        #expect(!RecentlyDeleted.isExpired(deletedAt, now: lastDay.addingTimeInterval(86_399), calendar: calendar))
        #expect(RecentlyDeleted.isExpired(deletedAt, now: lastDay.addingTimeInterval(86_400), calendar: calendar))
    }

    @Test func aMeetingDeletedLateInTheEveningIsKeptMoreThanThirtyFullDays() throws {
        let deletedAt = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23, minute: 59)))
        let thirtyDaysLater = deletedAt.addingTimeInterval(30 * 86_400)

        #expect(!RecentlyDeleted.isExpired(deletedAt, now: thirtyDaysLater, calendar: calendar))
        #expect(
            !RecentlyDeleted.isExpired(
                deletedAt, now: deletedAt.addingTimeInterval(29 * 86_400 + 120), calendar: calendar))
    }

    @Test func theLastDeletedComesFirst() {
        let early = Meeting(title: "B", createdAt: date, origin: .imported("b.m4a"), deletedAt: date)
        let late = Meeting(
            title: "A", createdAt: date, origin: .imported("a.m4a"), deletedAt: date.addingTimeInterval(60))
        #expect([early, late].sorted(by: Meeting.lastDeletedFirst).map(\.title) == ["A", "B"])
    }
}
