import Foundation

extension RecordingText {
    static var stoppedForSpace: String {
        localized("Recording stopped: there wasn’t enough space left. The audio is kept.")
    }

    static func title(of alert: RecordingAlert) -> String {
        switch alert {
        case .voiceLost(let since, _):
            localized("Your voice hasn’t been recorded since \(Wording.clock(since))")
        case .nothingHeard:
            localized("Nothing heard from the call since the start")
        case .lowDisk(let available, _):
            localized("Only \(Wording.size(available)) left on your Mac")
        case .speakers:
            localized("The call is playing through your speakers")
        case .microphoneChanged(let at, _, _, _):
            localized("Microphone changed at \(Wording.clock(at))")
        case .microphoneCut(let at, _):
            localized("Microphone interrupted at \(Wording.clock(at))")
        }
    }

    @MainActor
    static func explanation(of alert: RecordingAlert, in recording: OngoingRecording) -> String {
        switch alert {
        case .voiceLost(_, let callIsRecorded):
            return [
                localized("Bilby can’t find a microphone anymore."),
                callIsRecorded
                    ? stillRecorded(recording.call)
                    : recording.hasHeardNothing ? localized("Nothing heard from the call either.") : nil,
                localized("Connect a microphone or a headset, and your voice comes back by itself."),
            ].compactMap { $0 }.joined(separator: " ")
        case .nothingHeard:
            let length = Wording.audioLength(wholeMinutes(Double(recording.seconds)))
            return localized(
                "If someone spoke in the last \(length), Bilby probably isn’t allowed to record your Mac’s sound.")
        case .lowDisk(_, let left):
            return localized(
                "Enough to record for about \(timeLeft(left)) more. After that, Bilby stops the recording by itself and keeps the audio."
            )
        case .speakers:
            return localized(
                "Your microphone hears it too. Bilby will remove it from your voice after the call, but headphones give a better result."
            )
        case .microphoneChanged(_, let interruption, let from, let to):
            return localized("\(to) replaces \(from), after a \(Wording.audioLength(interruption)) gap.")
        case .microphoneCut(_, let interruption):
            return localized("Your voice is being recorded again, after a \(Wording.audioLength(interruption)) gap.")
        }
    }

    static func short(_ alert: RecordingAlert) -> String? {
        switch alert.kind {
        case .voiceLost: localized("Your voice isn’t being recorded")
        case .nothingHeard: localized("Nothing heard from the call")
        case .lowDisk: localized("Low on space")
        case .speakers, .microphoneChanged: nil
        }
    }

    static func shortest(_ alert: RecordingAlert) -> String? {
        switch alert.kind {
        case .voiceLost: localized("No microphone")
        case .nothingHeard: localized("Call not heard")
        case .lowDisk, .speakers, .microphoneChanged: short(alert)
        }
    }

    @MainActor
    static func notice(of alert: RecordingAlert, in recording: OngoingRecording) -> String? {
        switch alert {
        case .voiceLost(_, let callIsRecorded):
            let lost = localized("Your voice isn’t being recorded anymore.")
            return callIsRecorded ? "\(lost) \(stillRecorded(recording.call))" : lost
        case .nothingHeard:
            return localized("Nothing heard from the call since the start. Open Bilby to check.")
        case .lowDisk(_, let left):
            return localized("Low on space: about \(timeLeft(left)) of recording left.")
        case .speakers, .microphoneChanged, .microphoneCut:
            return nil
        }
    }

    static func note(_ note: RecordingNote) -> String {
        switch note {
        case .interrupted(let end):
            return localized("The recording was cut off at \(Wording.clock(end)).")
        case .outOfSpace(let end):
            return localized("The recording stopped at \(Wording.clock(end)): there wasn’t enough space left.")
        case .voiceMissing(let spans, let isForLackOfMicrophone, let isCallComplete):
            let missing =
                isForLackOfMicrophone
                ? localized("Your voice is missing \(times(spans)): no microphone.")
                : localized("Your voice is missing \(times(spans)).")
            return isCallComplete ? "\(missing) \(localized("The call is complete."))" : missing
        case .callMissing(let spans, let isVoiceComplete):
            let missing = localized("The call is missing \(times(spans)).")
            return isVoiceComplete ? "\(missing) \(localized("Your voice is complete."))" : missing
        case .bothMissing(let spans):
            return localized("Your voice and the call are missing \(times(spans)).")
        }
    }

    private static func stillRecorded(_ call: OngoingRecording.Call) -> String {
        call == .none
            ? localized("The Mac audio is still being recorded.") : localized("The call is still being recorded.")
    }

    private static func times(_ spans: [DateInterval]) -> String {
        spans.map { span in
            let (start, end) = (Wording.clock(span.start), Wording.clock(span.end))
            return start == end
                ? localized("for \(Wording.audioLength(span.duration)) at \(start)")
                : localized("from \(start) to \(end)")
        }.formatted(.list(type: .and).locale(Wording.locale))
    }

    static func timeLeft(_ minutes: Int) -> String {
        Wording.audioLength(Double(minutes < 10 ? max(1, minutes) : minutes / 10 * 10) * 60)
    }

    private static func wholeMinutes(_ seconds: TimeInterval) -> TimeInterval {
        seconds < 60 ? seconds : (seconds / 60).rounded(.down) * 60
    }
}
