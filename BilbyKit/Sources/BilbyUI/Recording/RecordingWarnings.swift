import Foundation

extension RecordingText {
    static var stoppedForSpace: String {
        localized("Recording stopped: there wasn’t enough space left. The audio is kept.")
    }

    static func title(of alert: RecordingAlert) -> String {
        switch alert {
        case .voiceLost(let since?):
            localized("Your voice hasn’t been recorded since \(Wording.clock(since))")
        case .voiceLost(nil):
            localized("Your voice hasn’t been recorded since the start")
        case .nothingHeard:
            localized("Nothing heard from the call since the start")
        case .lowDisk(let available, _):
            localized("Only \(Wording.size(available)) left on your Mac")
        case .microphoneChanged(let at, _, _, _):
            localized("Microphone changed at \(Wording.clock(at))")
        case .microphoneCut(let at, _):
            localized("Microphone interrupted at \(Wording.clock(at))")
        }
    }

    @MainActor
    static func explanation(of alert: RecordingAlert, in recording: OngoingRecording) -> String {
        switch alert {
        case .voiceLost(let since):
            return lostVoice(since: since, in: recording)
        case .nothingHeard:
            let length = Wording.audioLength(wholeMinutes(Double(recording.seconds)))
            return localized(
                "If someone spoke in the last \(length), Bilby probably isn’t allowed to record your Mac’s sound.")
        case .lowDisk(_, let left):
            return localized(
                "Enough to record for about \(timeLeft(left)) more. After that, Bilby stops the recording by itself and keeps the audio."
            )
        case .microphoneChanged(_, let interruption, let from, let to):
            return localized("\(to) replaces \(from), after a \(Wording.audioLength(interruption)) gap.")
        case .microphoneCut(_, let interruption):
            return localized("Your voice is being recorded again, after a \(Wording.audioLength(interruption)) gap.")
        }
    }

    @MainActor
    static func lostVoice(since: Date?, in recording: OngoingRecording) -> String {
        [
            "\(title(of: .voiceLost(since: since))).",
            recording.isCallRecorded
                ? stillRecorded(recording.call)
                : recording.hasHeardNothing ? localized("Nothing heard from the call either.") : nil,
            since == nil
                ? localized("Connect a microphone or a headset, and Bilby records your voice right away.")
                : localized("Connect a microphone or a headset, and your voice comes back by itself."),
        ].compactMap { $0 }.joined(separator: " ")
    }

    static func short(_ alert: RecordingAlert) -> String? {
        switch alert.kind {
        case .voiceLost:
            alert == .voiceLost(since: nil)
                ? localized("Your voice isn’t recorded") : localized("Your voice isn’t being recorded")
        case .nothingHeard: localized("Nothing heard from the call")
        case .lowDisk: localized("Low on space")
        case .microphoneChanged: nil
        }
    }

    static func shortest(_ alert: RecordingAlert) -> String? {
        switch alert.kind {
        case .voiceLost: localized("No microphone")
        case .nothingHeard: localized("Call not heard")
        case .lowDisk, .microphoneChanged: short(alert)
        }
    }

    @MainActor
    static func notice(of alert: RecordingAlert, in recording: OngoingRecording) -> String? {
        switch alert {
        case .voiceLost(let since):
            let lost =
                since == nil
                ? localized("Your voice isn’t recorded: no microphone.")
                : localized("Your voice isn’t being recorded anymore.")
            return recording.isCallRecorded ? "\(lost) \(stillRecorded(recording.call))" : lost
        case .nothingHeard:
            return localized("Nothing heard from the call since the start. Open Bilby to check.")
        case .lowDisk(_, let left):
            return localized("Low on space: about \(timeLeft(left)) of recording left.")
        case .microphoneChanged, .microphoneCut:
            return nil
        }
    }

    static func note(_ note: RecordingNote) -> String {
        switch note {
        case .interrupted(let end):
            return localized("The recording was cut off at \(Wording.clock(end)).")
        case .outOfSpace(let end):
            return localized("The recording stopped at \(Wording.clock(end)): there wasn’t enough space left.")
        case .callNeverHeard:
            return localized("Nothing heard from the call: only your voice was recorded.")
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

    static func missing(_ sound: SoundGap) -> String {
        let (start, end) = (TimeLink.marked(sound.span.lowerBound), TimeLink.marked(sound.span.upperBound))
        return switch sound.source {
        case .voice: localized("Your voice isn’t recorded here · \(start) – \(end)")
        case .call: localized("The call isn’t recorded here · \(start) – \(end)")
        case .both: localized("Your voice and the call aren’t recorded here · \(start) – \(end)")
        }
    }

    private static func times(_ spans: [ClosedRange<TimeInterval>]) -> String {
        spans.map { span in
            localized("from \(TimeLink.marked(span.lowerBound)) to \(TimeLink.marked(span.upperBound))")
        }.formatted(.list(type: .and).locale(Wording.locale))
    }

    static func timeLeft(_ minutes: Int) -> String {
        Wording.audioLength(Double(minutes < 10 ? max(1, minutes) : minutes / 10 * 10) * 60)
    }

    private static func wholeMinutes(_ seconds: TimeInterval) -> TimeInterval {
        seconds < 60 ? seconds : (seconds / 60).rounded(.down) * 60
    }
}
