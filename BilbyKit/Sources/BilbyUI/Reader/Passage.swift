import BilbyCore
import BilbyEngines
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

struct Piece: Equatable, Sendable {
    let segment: Int
    let start: TimeInterval
    let end: TimeInterval
    let range: NSRange
    let words: [SpokenWord]
}

struct Passage: Equatable, Sendable {
    var voice: Voice?
    var start: TimeInterval?
    var end: TimeInterval?
    var text: String
    var continues = false
    var pieces: [Piece] = []

    var hasHead: Bool { !continues && (voice != nil || start != nil) }

    static let pause: TimeInterval = 2
    static let longParagraph = 500

    static func passages(of transcript: Transcript) -> [Passage] {
        var numbers: [String: Int] = [:]
        var passages: [Passage] = []
        var previous: (segment: Segment, voice: Voice?)?
        for (number, segment) in transcript.segments.enumerated() {
            let paragraphs = segment.text.split(whereSeparator: \.isNewline)
                .map(trimmed)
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
            let words = transcript.timing == .none ? [] : words(of: segment)
            for (index, paragraph) in paragraphs.enumerated() {
                if index == 0, joins, let last = passages.indices.last {
                    passages[last].text += " " + paragraph
                    passages[last].end = segment.end
                } else {
                    passages.append(
                        Passage(
                            voice: voice, start: transcript.timing == .none ? nil : segment.start,
                            end: transcript.timing == .none ? nil : segment.end, text: String(paragraph),
                            continues: sameVoice || index > 0))
                }
                guard transcript.timing != .none, let start = segment.start, let last = passages.indices.last else {
                    continue
                }
                let length = paragraph.utf16.count
                let place = passages[last].text.utf16.count - length
                passages[last].pieces.append(
                    Piece(
                        segment: number, start: start, end: max(start, segment.end ?? start),
                        range: NSRange(location: place, length: length),
                        words: words.compactMap { word in
                            guard paragraph.startIndex <= word.place.lowerBound,
                                word.place.upperBound <= paragraph.endIndex
                            else { return nil }
                            var range = NSRange(word.place, in: paragraph)
                            range.location += place
                            return SpokenWord(start: word.start, range: range)
                        }))
            }
            previous = (segment, voice)
        }
        return passages
    }

    private static func trimmed(_ paragraph: Substring) -> Substring {
        var text = paragraph.drop(while: \.isWhitespace)
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }

    private static func words(of segment: Segment) -> [(start: TimeInterval, place: Range<String.Index>)] {
        guard let words = segment.words else { return [] }
        return zip(words, TimedText(segment.text).places(of: words)).compactMap { word, place in
            place.map { (word.start, $0) }
        }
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
        [voiceName, start.map(Wording.spokenLength)].compactMap { $0 }.joined(separator: ", ")
    }
}
