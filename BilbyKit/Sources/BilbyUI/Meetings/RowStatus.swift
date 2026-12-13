import BilbyCore
import Foundation

enum RowStatus: Equatable {
    case progress(Double, String)
    case answering(since: Date)
    case plain(String)
    case warning(String)
    case failure(String)

    func text(now: Date) -> String {
        switch self {
        case .progress(let share, let step): "\(step) · \(Wording.percent(share))"
        case .answering(let since): localized("Transcribing · \(Wording.elapsed(now.timeIntervalSince(since)))")
        case .plain(let text), .warning(let text), .failure(let text): text
        }
    }
}

extension MeetingsModel {
    func rowStatus(of meeting: Meeting) -> RowStatus? {
        if let job = jobs[meeting.id] {
            switch job.step {
            case .importing: return .progress(job.share ?? 0, localized("Import"))
            case .queued: return .plain(localized("Waiting"))
            case .preparing: return .progress(job.share ?? 0, localized("Preparation"))
            case .uploading: return .progress(job.share ?? 0, localized("Upload"))
            case .transcribing(let since, _, _): return .answering(since: since)
            }
        }
        if let problem = problem(of: meeting) { return .failure(problem.label) }
        guard meeting.transcription.state == .done else { return .plain(localized("Not transcribed yet")) }
        return meeting.transcription.result?.timing == Timing.none ? .warning(localized("No timing")) : nil
    }

    func facts(of meeting: Meeting) -> [String] {
        let voices = meeting.transcription.state == .done ? meeting.transcription.result?.voices : nil
        return [
            Wording.time(meeting.createdAt),
            meeting.duration > 0 ? Wording.audioLength(meeting.duration) : nil,
            voices.map { $0 == 1 ? localized("1 voice") : localized("\($0) voices") },
        ].compactMap { $0 }
    }

    func origin(of result: TranscriptionResult) -> String {
        let timing =
            switch result.timing {
            case .word: localized("timing per passage and per word")
            case .segment: localized("timing per passage")
            case .none: localized("no timing")
            }
        return localized("Transcribed by \(result.engine.name) (\(result.engine.model)) · \(timing)")
    }
}
