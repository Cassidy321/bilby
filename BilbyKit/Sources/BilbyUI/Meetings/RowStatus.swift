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
            case .assembling, .preparing, .preparingCall: return .progress(job.share ?? 0, localized("Preparation"))
            case .uploading, .uploadingCall: return .progress(job.share ?? 0, localized("Upload"))
            case .transcribing(let since, _, _), .transcribingCall(let since, _): return .answering(since: since)
            }
        }
        if let problem = problem(of: meeting) {
            return problem.isWarning ? .warning(problem.label) : .failure(problem.label)
        }
        guard let result = meeting.transcription.result else { return .plain(localized("Not transcribed yet")) }
        return result.timing == Timing.none ? .warning(localized("No timing")) : nil
    }

    func length(of meeting: Meeting) -> TimeInterval? {
        [meeting.duration, countedDurations[meeting.id]].compactMap { $0 }.first { $0 > 0 }
    }

    func facts(of meeting: Meeting) -> [String] {
        let voices = meeting.transcription.result?.voices
        return [
            Wording.time(meeting.createdAt),
            length(of: meeting).map(Wording.audioLength),
            voices.map { $0 == 1 ? localized("1 voice") : localized("\($0) voices") },
        ].compactMap { $0 }
    }

    func origin(of engine: EngineReference) -> String {
        localized("Transcribed by \(engine.name) (\(engine.model))")
    }
}
