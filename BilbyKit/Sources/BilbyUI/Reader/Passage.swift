import BilbyCore
import Foundation

enum Voice: Hashable, Sendable {
    case me
    case call
    case number(Int)

    var name: String {
        switch self {
        case .me: localized("Me")
        case .call: localized("The call")
        case .number(let number): localized("Voice \(number)")
        }
    }
}

struct Passage: Equatable, Sendable {
    var voice: Voice?
    var start: TimeInterval?
    var text: String
    var continues = false

    var hasHead: Bool { !continues && (voice != nil || start != nil) }

    static let pause: TimeInterval = 2
    static let longParagraph = 500

    static func passages(of transcript: Transcript) -> [Passage] {
        var numbers: [String: Int] = [:]
        var passages: [Passage] = []
        var previous: (segment: Segment, voice: Voice?)?
        for segment in transcript.segments {
            let paragraphs = segment.text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !paragraphs.isEmpty else { continue }
            let voice = voice(of: segment, numbers: &numbers)
            let sameVoice = voice != nil && voice == previous?.voice
            let joins =
                previous.map {
                    $0.voice == voice
                        && flows(
                            from: $0.segment, into: segment, paragraph: passages.last?.text ?? "",
                            timing: transcript.timing)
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
            previous = (segment, voice)
        }
        return passages
    }

    private static func voice(of segment: Segment, numbers: inout [String: Int]) -> Voice? {
        guard segment.track != .microphone else { return .me }
        guard let speaker = segment.speaker else { return segment.track == .system ? .call : nil }
        let number = numbers[speaker] ?? numbers.count + 1
        numbers[speaker] = number
        return .number(number)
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
        voice?.name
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
