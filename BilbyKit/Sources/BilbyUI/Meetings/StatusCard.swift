import BilbyCore
import BilbyEngines
import BilbyStorage
import Foundation

struct StatusCard: Equatable {
    enum Bar: Equatable {
        case share(Double)
        case running
    }

    struct Track: Equatable {
        let name: String
        let bars: [Bar]
        let share: Double
    }

    enum Action: Hashable {
        case cancelImport
        case cancel
        case transcribe
        case retry
        case retranscribe
        case addEngine
        case changeKey
        case editEngine
        case limitAndRetry(Int)
        case showInFinder

        var title: String {
            switch self {
            case .cancelImport: localized("Cancel Import")
            case .cancel: localized("Cancel")
            case .transcribe: localized("Transcribe")
            case .retry: localized("Try Again")
            case .retranscribe: localized("Transcribe Again")
            case .addEngine: localized("Add an Engine…")
            case .changeKey: localized("Change Key…")
            case .editEngine: localized("Edit Engine…")
            case .limitAndRetry(let bytes): localized("Limit to \(Wording.megabytes(Int64(bytes))) MB and Try Again")
            case .showInFinder: localized("Show in Finder")
            }
        }

        var cancels: Bool { self == .cancel || self == .cancelImport }
        var starts: Bool {
            switch self {
            case .transcribe, .retry, .limitAndRetry: true
            default: false
            }
        }
    }

    var title: String
    var number: String?
    var bars: [Bar] = []
    var tracks: [Track] = []
    var share: Double?
    var quote: String?
    var note: String
    var action: Action?
    var secondary: Action?
    var isFailure = false
    var isWarning = false

    var actions: [Action] { [action, secondary].compactMap { $0 } }

    var badge: StatusBadge? { isFailure ? .failure : isWarning ? .warning : nil }
}

extension Meeting {
    var uploadSize: Int64 { Int64(duration * Double(AudioFormat.upload.bitRate) / 8) }
}

extension MeetingsModel {
    static let usualPatience: TimeInterval = 120
    static let patienceWithoutHistory: TimeInterval = 600

    func card(for meeting: Meeting, now: Date) -> StatusCard? {
        if let job = jobs[meeting.id] { return keepingText(card(for: meeting, job: job, now: now), of: meeting, job) }
        if isFromNewerBilby(meeting) { return readOnlyCard(for: meeting) }
        if meeting.needsAssembly, let problem = problem(of: meeting) { return assemblyCard(for: problem, of: meeting) }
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
        let hasNewEngine =
            switch cause(of: meeting) {
            case .key(let refused): engine.accountID != refused
            default: engine.id != meeting.transcription.engineID
            }
        let route = localized("It will go to \(place).")
        guard !hasNewEngine || !problem.keepsAudio else {
            return StatusCard(
                title: problem.title, note: localized("The audio is kept. \(route)"), action: .retry,
                isFailure: !problem.isWarning, isWarning: problem.isWarning)
        }
        let fix = problem.fix.flatMap { engines.settings.isReadOnly && $0 != .showInFinder ? nil : $0 }
        let quote = serverAnswers[meeting.id].map { localized("Answer from \(account.name): “\($0)”") }
        let repair =
            problem.fix != nil && fix == nil
            ? localized("These settings come from a newer version of Bilby. Update Bilby to change them.")
            : problem.advice
        let advice = hasNewEngine ? "\(repair) \(route)" : repair
        let retry: StatusCard.Action? = problem.canRetry ? .retry : nil
        return StatusCard(
            title: problem.title, quote: quote,
            note: problem.keepsAudio ? localized("The audio is kept. \(advice)") : advice,
            action: fix ?? retry, secondary: fix == nil ? nil : retry, isFailure: !problem.isWarning,
            isWarning: problem.isWarning)
    }

    private func assemblyCard(for problem: TranscriptionProblem, of meeting: Meeting) -> StatusCard {
        let route = failedWithoutSending(meeting) ? nil : route
        return StatusCard(
            title: problem.title,
            note: problem.keepsAudio
                ? localized("The audio is kept. \([route, problem.advice].compactMap { $0 }.joined(separator: " "))")
                : problem.advice,
            action: problem.fix ?? .retry, secondary: problem.fix != nil && problem.canRetry ? .retry : nil,
            isFailure: !problem.isWarning, isWarning: problem.isWarning)
    }

    private var startAction: StatusCard.Action? {
        guard engines.isLoaded else { return nil }
        return engines.defaultEngine == nil ? .addEngine : .transcribe
    }

    func action(during job: MeetingJob) -> StatusCard.Action? {
        guard !job.isSaving else { return nil }
        return job.isOnlyAssembling ? startAction : job.isImporting ? .cancelImport : .cancel
    }

    private func keepingText(_ card: StatusCard, of meeting: Meeting, _ job: MeetingJob) -> StatusCard {
        var card = card
        if job.isSaving { card.action = nil }
        guard !job.isImporting, !job.isOnlyAssembling, hasTranscript(meeting) else { return card }
        let kept =
            hasCorrections(meeting.id)
            ? localized(
                "Your text and corrections stay here until it’s done. Meanwhile, you can read and listen, but not correct."
            )
            : localized("This text stays here until it’s done. Meanwhile, you can read and listen, but not correct.")
        card.note = [card.note, kept].filter { !$0.isEmpty }.joined(separator: " ")
        return card
    }

    private func progressCard(_ title: String, share: Double?, note: String, action: StatusCard.Action?) -> StatusCard {
        let share = share ?? 0
        return StatusCard(
            title: title, number: Wording.percent(share), bars: [.share(share)], share: share, note: note,
            action: action)
    }

    private func assemblingCard(_ job: MeetingJob) -> StatusCard {
        let account = engines.defaultEngine.flatMap(engines.account)
        return progressCard(
            localized("Preparing the audio"), share: job.share,
            note: account.map {
                localized(
                    "Bilby is putting this recording in order. Nothing leaves until you click Transcribe: the audio will then go to \(AudioRoute.place(of: $0))."
                )
            } ?? localized("Bilby is putting this recording in order. It will need an engine to be transcribed."),
            action: action(during: job))
    }

    private func preparingCard(_ job: MeetingJob, place: String, inTwoTracks: Bool) -> StatusCard {
        progressCard(
            localized("Preparing the upload"), share: job.share,
            note: inTwoTracks
                ? localized(
                    "Bilby is removing the silences and the echo from your voice, then the two tracks will go to \(place)."
                ) : localized("The audio will go to \(place)."),
            action: .cancel)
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
            let unsynced = localized(
                "\(engine.name) didn’t return any timing: the transcript doesn’t follow the audio.")
            let missing =
                meeting.origin.kind == .recorded
                ? "\(unsynced) \(localized("So Bilby can’t tell your voice from the call."))" : unsynced
            guard let chosen = engines.defaultEngine,
                chosen.id == meeting.transcription.engineID || chosen.name == engine.name
            else {
                return StatusCard(
                    title: localized("No timing"), note: withRoute(missing), action: .retranscribe, isWarning: true)
            }
            return StatusCard(
                title: localized("No timing"),
                note:
                    "\(missing) \(localized("To get timing, choose another engine at the bottom left, then transcribe again."))",
                action: .retranscribe, isWarning: true)
        }
    }

    private func withRoute(_ note: String) -> String {
        [note, route].compactMap { $0 }.joined(separator: " ")
    }

    private var route: String? {
        engines.defaultEngine.flatMap(engines.account).map { localized("It will go to \(AudioRoute.place(of: $0)).") }
    }

    private func card(for meeting: Meeting, job: MeetingJob, now: Date) -> StatusCard {
        let engine = engines.engine(job.engineID)
        let account = engine.flatMap(engines.account)
        let name = engine?.name ?? ""
        let place = account.map(AudioRoute.place) ?? ""
        switch job.step {
        case .importing:
            let note =
                engine != nil
                ? localized("It will then go to \(place).")
                : engines.defaultEngine != nil
                    ? localized("Bilby keeps a copy. You can transcribe it afterwards.")
                    : localized("Bilby keeps a copy. It needs an engine to be transcribed.")
            return progressCard(
                localized("Importing the audio"), share: job.share, note: note, action: .cancelImport)
        case .assembling:
            guard let engineID = job.engineID else { return assemblingCard(job) }
            return preparingCard(job, place: place, inTwoTracks: leavesInTwoTracks(meeting.id, with: engineID))
        case .queued:
            let place = place.contains(",") ? "\(place)," : place
            return StatusCard(
                title: localized("Waiting"), bars: [.share(0)],
                note: localized("This meeting will go to \(place) after the transcriptions in progress."),
                action: .cancel)
        case .preparing:
            return preparingCard(job, place: place, inTwoTracks: false)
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
        case .preparingCall:
            return preparingCard(job, place: place, inTwoTracks: true)
        case .uploadingCall(let tracks):
            let leaving = tracks.leaving
            let total = Wording.megabytes(leaving.total, digits: 1...1)
            return StatusCard(
                title: localized("Uploading to \(name)"),
                number: localized("\(Wording.megabytes(leaving.sent, digits: 1...1)) of \(total) MB"),
                tracks: leaving.map(bars),
                note: [route(of: meeting, tracks: tracks, place: place), cutNote(leaving, engine: engine)]
                    .compactMap { $0 }.joined(separator: " "),
                action: .cancel)
        case .transcribingCall(let since, let tracks):
            let wait = now.timeIntervalSince(since)
            let length = Wording.audioLength(meeting.duration)
            return StatusCard(
                title: tracks.leaving.count > 1
                    ? localized("\(name) is transcribing \(length) of the call, in two tracks")
                    : localized("\(name) is transcribing \(length) of audio"),
                number: localized("for \(Wording.elapsed(wait))"), bars: [.running],
                note: waitingNote(for: meeting, engine: engine, host: account?.host ?? "", wait: wait, now: now),
                action: .cancel)
        }
    }

    private func bars(of upload: TrackUpload) -> StatusCard.Track {
        let total = upload.plan.total
        return StatusCard.Track(
            name: upload.track == .microphone ? localized("Your voice") : localized("The call"),
            bars: bars(sent: upload.sent, chunk: upload.chunk, plan: upload.plan),
            share: total > 0 ? Double(upload.sent) / Double(total) : 0)
    }

    private func route(of meeting: Meeting, tracks: [TrackUpload], place: String) -> String {
        let leaving = tracks.leaving
        guard leaving.count > 1 else {
            let isVoice = leaving.first?.track == .microphone
            if tracks.count > 1 {
                return isVoice
                    ? localized("The call is already transcribed: only your voice is going to \(place).")
                    : localized("Your voice is already transcribed: only the call is going to \(place).")
            }
            return isVoice
                ? localized("Bilby only heard your voice: it’s going to \(place), without the silences.")
                : localized("Bilby only heard the call: it’s going to \(place), without the silences.")
        }
        guard let recorded = meeting.origin.fileSize else {
            return localized("The two tracks are going separately to \(place), without the silences.")
        }
        let (from, to) = (Wording.megabytes(recorded), Wording.megabytes(tracks.total))
        return localized(
            "The two tracks are going separately to \(place), without the silences and compressed: \(from) MB recorded, \(to) MB sent."
        )
    }

    private func cutNote(_ tracks: [TrackUpload], engine: Engine?) -> String? {
        guard let engine, let limit = engine.uploadLimit, tracks.contains(where: { $0.plan.chunks > 1 }) else {
            return nil
        }
        let accepted = Wording.megabytes(Int64(limit))
        return localized("\(engine.name) accepts \(accepted) MB per upload: Bilby cut the audio at silences.")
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
            notices.promisesNotice
                ? localized("You can do something else, Bilby will let you know.")
                : localized("You can do something else."),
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
