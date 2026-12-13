import BilbyCore
import BilbyEngines
import BilbyStorage
import Foundation

struct StatusCard: Equatable {
    enum Bar: Equatable {
        case share(Double)
        case running
    }

    enum Action: Equatable {
        case cancelImport
        case cancel
        case transcribe
        case retry
        case retranscribe
        case addEngine

        var title: String {
            switch self {
            case .cancelImport: localized("Cancel Import")
            case .cancel: localized("Cancel")
            case .transcribe: localized("Transcribe")
            case .retry: localized("Try Again")
            case .retranscribe: localized("Transcribe Again")
            case .addEngine: localized("Add an Engine…")
            }
        }

        var cancels: Bool { self == .cancel || self == .cancelImport }
    }

    var title: String
    var number: String?
    var bars: [Bar] = []
    var share: Double?
    var note: String
    var action: Action?
    var isFailure = false
    var isWarning = false
}

extension Meeting {
    var uploadSize: Int64 { Int64(duration * Double(AudioFormat.upload.bitRate) / 8) }
}

extension MeetingJob {
    var share: Double? {
        switch step {
        case .importing(let done), .preparing(let done): done
        case .uploading(let sent, _, let plan): plan.total > 0 ? Double(sent) / Double(plan.total) : 0
        case .queued, .transcribing: nil
        }
    }
}

extension MeetingsModel {
    static let usualPatience: TimeInterval = 120
    static let patienceWithoutHistory: TimeInterval = 600

    func card(for meeting: Meeting, now: Date) -> StatusCard? {
        if let job = jobs[meeting.id] { return card(for: meeting, job: job, now: now) }
        if meeting.isReadOnly { return readOnlyCard(for: meeting) }
        if hasTranscript(meeting), problem(of: meeting) == nil { return transcriptCard(for: meeting) }
        if meeting.transcription.state == .done { return nil }
        guard let engine = engines.defaultEngine, let account = engines.account(for: engine) else {
            guard engines.isLoaded else { return nil }
            return StatusCard(
                title: localized("Not transcribed yet"),
                note: localized("The audio is kept in Bilby. It needs an engine to be transcribed."),
                action: .addEngine)
        }
        let place = AudioRoute.place(of: account)
        guard let problem = problem(of: meeting) else {
            return StatusCard(
                title: localized("Not transcribed yet"),
                note: localized("The audio is kept in Bilby. It will go to \(place)."), action: .transcribe)
        }
        let hasNewEngine = engine.id != meeting.transcription.engineID
        let advice = hasNewEngine ? localized("It will go to \(place).") : problem.advice
        return StatusCard(
            title: problem.title, note: localized("The audio is kept. \(advice)"), action: .retry, isFailure: true)
    }

    private func readOnlyCard(for meeting: Meeting) -> StatusCard? {
        if reading(of: meeting.id) == .newer { return newerTranscriptCard }
        guard hasTranscript(meeting) else {
            return StatusCard(
                title: localized("Not transcribed yet"),
                note: localized("This meeting comes from a newer version of Bilby. Update Bilby to transcribe it."))
        }
        return StatusCard(
            title: localized("Read only"),
            note: localized(
                "This meeting comes from a newer version of Bilby. You can read it; update Bilby to transcribe it again."
            )
        )
    }

    private var newerTranscriptCard: StatusCard {
        StatusCard(
            title: localized("This transcript comes from a newer version of Bilby"),
            note: localized("Update Bilby to read it."))
    }

    private func transcriptCard(for meeting: Meeting) -> StatusCard? {
        switch reading(of: meeting.id) {
        case .newer:
            return newerTranscriptCard
        case .missing:
            return StatusCard(
                title: localized("Transcript not found"),
                note: withRoute(
                    localized(
                        "Its file is no longer in the meeting’s folder. The audio is kept: you can transcribe it again."
                    )),
                action: .retranscribe, isFailure: true)
        case .unreadable:
            return StatusCard(
                title: localized("Bilby can’t read this transcript"),
                note: withRoute(localized("Its file is damaged. The audio is kept: you can transcribe it again.")),
                action: .retranscribe, isFailure: true)
        case .text, .loading, nil:
            let engine = meeting.transcription.result?.engine ?? text(of: meeting.id)?.engine
            let timing = meeting.transcription.result?.timing ?? text(of: meeting.id)?.timing
            guard timing == Timing.none, let engine else { return nil }
            let missing = localized("\(engine.name) didn’t return any timing: the transcript doesn’t follow the audio.")
            guard let chosen = engines.defaultEngine,
                chosen.id == meeting.transcription.engineID || chosen.name == engine.name
            else {
                return StatusCard(
                    title: localized("No timing"), note: withRoute(missing), action: .retranscribe, isWarning: true)
            }
            return StatusCard(
                title: localized("No timing"),
                note:
                    "\(missing) \(localized("To get timing, choose another engine in the sidebar, then transcribe again."))",
                action: .retranscribe, isWarning: true)
        }
    }

    private func withRoute(_ note: String) -> String {
        guard let engine = engines.defaultEngine, let account = engines.account(for: engine) else { return note }
        let place = AudioRoute.place(of: account)
        return "\(note) \(localized("It will go to \(place)."))"
    }

    private func card(for meeting: Meeting, job: MeetingJob, now: Date) -> StatusCard {
        let engine = engines.engine(job.engineID)
        let account = engine.flatMap(engines.account)
        let name = engine?.name ?? ""
        let place = account.map(AudioRoute.place) ?? ""
        let percent = job.share.map(Wording.percent)
        switch job.step {
        case .importing(let done):
            let note =
                engine != nil
                ? localized("It will then go to \(place).")
                : engines.defaultEngine != nil
                    ? localized("Bilby keeps a copy. You can transcribe it afterwards.")
                    : localized("Bilby keeps a copy. It needs an engine to be transcribed.")
            return StatusCard(
                title: localized("Importing the audio"), number: percent, bars: [.share(done)], share: done, note: note,
                action: .cancelImport)
        case .queued:
            let place = place.contains(",") ? "\(place)," : place
            return StatusCard(
                title: localized("Waiting"), bars: [.share(0)],
                note: localized("This meeting will go to \(place) after the transcriptions in progress."),
                action: .cancel)
        case .preparing(let done):
            return StatusCard(
                title: localized("Preparing the upload"), number: percent, bars: [.share(done)], share: done,
                note: localized("The audio will go to \(place)."), action: .cancel)
        case .uploading(let sent, let chunk, let plan):
            let title =
                plan.chunks > 1
                ? localized("Uploading to \(name), part \(chunk) of \(plan.chunks)") : localized("Uploading to \(name)")
            let total = Wording.megabytes(plan.total, digits: 1...1)
            return StatusCard(
                title: title, number: localized("\(Wording.megabytes(sent, digits: 1...1)) of \(total) MB"),
                bars: bars(sent: sent, chunk: chunk, plan: plan), share: job.share,
                note: [route(of: meeting, plan: plan, place: place), cutNote(plan, engine: engine)]
                    .compactMap { $0 }.joined(separator: " "),
                action: .cancel)
        case .transcribing(let since, let chunk, let plan):
            let wait = now.timeIntervalSince(since)
            let title =
                plan.chunks > 1
                ? localized("Transcription by \(name), part \(chunk) of \(plan.chunks)")
                : localized("\(name) is transcribing \(Wording.audioLength(meeting.duration)) of audio")
            return StatusCard(
                title: title, number: localized("for \(Wording.elapsed(wait))"),
                bars: (1...plan.chunks).map { $0 < chunk ? .share(1) : $0 == chunk ? .running : .share(0) },
                note: waitingNote(for: meeting, engine: engine, host: account?.host ?? "", wait: wait, now: now),
                action: .cancel)
        }
    }

    private func bars(sent: Int64, chunk: Int, plan: UploadPlan) -> [StatusCard.Bar] {
        var before: Int64 = 0
        return plan.sizes.map { size in
            defer { before += size }
            return .share(size > 0 ? min(max(Double(sent - before) / Double(size), 0), 1) : 0)
        }
    }

    private func route(of meeting: Meeting, plan: UploadPlan, place: String) -> String {
        guard let original = meeting.origin.fileSize, original > plan.total else {
            return localized("The audio is going to \(place).")
        }
        let (from, to) = (Wording.megabytes(original), Wording.megabytes(plan.total))
        return localized("The audio, reduced from \(from) to \(to) MB, is going to \(place).")
    }

    private func cutNote(_ plan: UploadPlan, engine: Engine?) -> String? {
        guard let engine, let limit = engine.uploadLimit, let cut = plan.cuts.first else { return nil }
        let accepted = Wording.megabytes(Int64(limit))
        return plan.cuts.count == 1
            ? localized(
                "\(engine.name) accepts \(accepted) MB per upload: Bilby cut the audio at a silence, at \(Wording.position(cut))."
            )
            : localized("\(engine.name) accepts \(accepted) MB per upload: Bilby cut the audio at silences.")
    }

    private func waitingNote(for meeting: Meeting, engine: Engine?, host: String, wait: TimeInterval, now: Date)
        -> String
    {
        let past = engine.flatMap { lastResult(of: $0, besides: meeting.id) }
        if wait > Self.patience(for: meeting.duration, past: past) {
            return localized(
                "It’s taking longer than usual: \(host) hasn’t answered yet. You can wait, or cancel and change engines."
            )
        }
        return [
            past.map { Self.history($0, engine: engine?.name ?? "", now: now) },
            localized("You can do something else."),
        ]
        .compactMap { $0 }.joined(separator: " ")
    }

    struct PastTranscription: Equatable {
        let result: TranscriptionResult
        let duration: TimeInterval
    }

    func lastResult(of engine: Engine, besides id: UUID) -> PastTranscription? {
        meetings.compactMap { meeting in
            guard meeting.id != id, meeting.duration > 0, meeting.transcription.state == .done,
                meeting.transcription.engineID == engine.id, let result = meeting.transcription.result,
                result.engine.model == engine.model
            else { return nil }
            return PastTranscription(result: result, duration: meeting.duration)
        }
        .max { $0.result.finishedAt < $1.result.finishedAt }
    }

    static func patience(for duration: TimeInterval, past: PastTranscription?) -> TimeInterval {
        guard let past else { return patienceWithoutHistory }
        return max(usualPatience, past.result.elapsed / past.duration * duration * 3)
    }

    static func history(
        _ past: PastTranscription, engine: String, now: Date, calendar: Calendar = .current
    ) -> String {
        let date = past.result.finishedAt
        let took = Wording.elapsed(past.result.elapsed)
        let audio = Wording.audioLength(past.duration)
        if calendar.isDate(date, inSameDayAs: now) {
            return calendar.component(.hour, from: date) < 12
                ? localized("This morning, \(engine) took \(took) for \(audio) of audio.")
                : localized("Earlier today, \(engine) took \(took) for \(audio) of audio.")
        }
        if Wording.isYesterday(date, now: now, calendar: calendar) {
            return localized("Yesterday, \(engine) took \(took) for \(audio) of audio.")
        }
        let day = date.formatted(.dateTime.day().month(.wide))
        return localized("On \(day), \(engine) took \(took) for \(audio) of audio.")
    }
}
