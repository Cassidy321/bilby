import BilbyCore
import Foundation

struct Passage: Equatable, Sendable {
    var voice: Int?
    var start: TimeInterval?
    var text: String
    var continues = false

    var hasHead: Bool { !continues && (voice != nil || start != nil) }

    static let pause: TimeInterval = 2
    static let longParagraph = 500

    static func passages(of transcript: Transcript) -> [Passage] {
        var voices: [String: Int] = [:]
        var passages: [Passage] = []
        var previous: Segment?
        for segment in transcript.segments {
            let paragraphs = segment.text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !paragraphs.isEmpty else { continue }
            let voice = segment.speaker.map { speaker in
                voices[speaker]
                    ?? {
                        voices[speaker] = voices.count + 1
                        return voices.count
                    }()
            }
            let sameVoice = segment.speaker != nil && segment.speaker == previous?.speaker
            let joins =
                previous.map {
                    $0.speaker == segment.speaker
                        && flows(
                            from: $0, into: segment, paragraph: passages.last?.text ?? "", timing: transcript.timing)
                } ?? false
            for (index, paragraph) in paragraphs.enumerated() {
                if index == 0, joins, let last = passages.indices.last {
                    passages[last].text += " " + paragraph
                } else {
                    passages.append(
                        Passage(
                            voice: voice, start: transcript.timing == .none ? nil : segment.start, text: paragraph,
                            continues: sameVoice || index > 0))
                }
            }
            previous = segment
        }
        return passages
    }

    private static func flows(from previous: Segment, into next: Segment, paragraph: String, timing: Timing) -> Bool {
        guard timing != .none, let end = previous.end ?? previous.start, let start = next.start, start - end < pause
        else { return false }
        let endsSentence = paragraph.last.map { ".?!…".contains($0) } ?? false
        return paragraph.count < longParagraph || !endsSentence
    }

    static func plainText(of passages: [Passage]) -> String {
        var lines: [String] = []
        for passage in passages {
            if !passage.continues, !lines.isEmpty { lines.append("") }
            if passage.hasHead {
                lines.append([passage.voiceName, passage.time].compactMap { $0 }.joined(separator: " · "))
            }
            lines.append(passage.text)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    var voiceName: String? {
        voice.map { localized("Voice \($0)") }
    }

    var time: String? {
        start.map(Wording.position)
    }

    var spokenHead: String {
        var style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .wide)
        style.locale = Wording.locale
        let time = start.map { Duration.seconds(Int($0)).formatted(style) }
        return [voiceName, time].compactMap { $0 }.joined(separator: ", ")
    }
}
