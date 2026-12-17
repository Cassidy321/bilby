import Foundation

enum PlaybackText {
    static func spokenPosition(_ position: TimeInterval, of length: TimeInterval) -> String {
        localized("\(Wording.spokenLength(position)) of \(Wording.spokenLength(length))")
    }

    static func tip(
        at time: TimeInterval, within reach: TimeInterval = 0, in text: TranscriptText?, gaps: RecordingGaps
    ) -> String {
        [Wording.position(time), missing(at: time, within: reach, in: gaps) ?? text?.passage(at: time)?.voiceName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func missing(
        at time: TimeInterval, within reach: TimeInterval = 0, in gaps: RecordingGaps
    ) -> String? {
        let aimed = max(0, time - reach)...(time + reach)
        return switch (gaps.voice.contains { $0.overlaps(aimed) }, gaps.call.contains { $0.overlaps(aimed) }) {
        case (true, true): localized("your voice and the call are missing")
        case (true, false): localized("your voice is missing")
        case (false, true): localized("the call is missing")
        case (false, false): nil
        }
    }
}
