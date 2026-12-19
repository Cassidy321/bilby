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

    var rank: Int {
        switch self {
        case .me: 0
        case .call: 1
        case .number(let number): 1 + number
        }
    }
}

struct VoiceNames: Equatable, Sendable {
    private(set) var given: [Voice: String] = [:]
    private(set) var roots: [Voice: Voice] = [:]

    init() {}

    init(_ edits: Edits, labels: [Voice: VoiceLabel]) {
        let voices = Dictionary(labels.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        for (voice, label) in labels {
            given[voice] = edits.name(of: label)
            if let root = edits.rootLabel(of: label).flatMap({ voices[$0] }), root != voice { roots[voice] = root }
        }
    }

    func root(of voice: Voice) -> Voice {
        roots[voice] ?? voice
    }

    func name(of voice: Voice) -> String {
        given[voice] ?? root(of: voice).name
    }

    func isNamed(_ voice: Voice) -> Bool {
        given[voice] != nil
    }
}

struct Piece: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case original
        case corrected
        case removed
    }

    let segment: Int
    var paragraph = 0
    let start: TimeInterval
    let end: TimeInterval
    var range: NSRange
    var words: [SpokenWord]
    var state = State.original
}

struct Passage: Equatable, Sendable {
    var voice: Voice?
    var start: TimeInterval?
    var end: TimeInterval?
    var text: String
    var continues = false
    var pieces: [Piece] = []
    var isGiven = false

    var hasHead: Bool { !continues && !isRemoved && (voice != nil || start != nil) }

    var isRemoved: Bool { !pieces.isEmpty && pieces.allSatisfy { $0.state == .removed } }

    var isCorrected: Bool { !isRemoved && pieces.contains { $0.state != .original } }

    static let pause: TimeInterval = 2
    static let longParagraph = 500

    static func passages(
        of transcript: Transcript, corrections: [Int: String] = [:], given: [Int: Voice] = [:]
    ) -> [Passage] {
        applying(corrections, given: given, to: structure(of: transcript), of: transcript)
    }

    static func applying(
        _ corrections: [Int: String], given: [Int: Voice] = [:], to passages: [Passage], of transcript: Transcript
    ) -> [Passage] {
        guard !corrections.isEmpty || !given.isEmpty, transcript.timing != .none else { return passages }
        var changed = given.isEmpty ? passages : regrouped(passages.map { $0.given(given) })
        if !corrections.isEmpty {
            let lines = CorrectedLines(transcript, corrections: corrections)
            changed = changed.map { $0.corrected(by: lines) }
        }
        return headsMoved(changed)
    }

    private func given(_ voices: [Int: Voice]) -> Passage {
        guard let voice = pieces.lazy.compactMap({ voices[$0.segment] }).first else { return self }
        var passage = self
        passage.voice = voice
        passage.isGiven = true
        return passage
    }

    private static func regrouped(_ passages: [Passage]) -> [Passage] {
        var grouped = passages
        for index in grouped.indices {
            let followsItsSegment = (grouped[index].pieces.first?.paragraph ?? 0) > 0
            let voice = grouped[index].voice
            grouped[index].continues =
                followsItsSegment || (index > 0 && voice != nil && voice == grouped[index - 1].voice)
        }
        return grouped
    }

    private func corrected(by lines: CorrectedLines) -> Passage {
        guard pieces.contains(where: { lines.isCorrected($0.segment) }) else { return self }
        var passage = self
        var parts: [String] = []
        var length = 0
        for index in pieces.indices {
            let piece = pieces[index]
            let original = (text as NSString).substring(with: piece.range)
            let shown = lines.isCorrected(piece.segment) ? lines.line(piece.paragraph, of: piece.segment) : original
            let place = length + (parts.isEmpty || shown.isEmpty ? 0 : 1)
            passage.pieces[index].range = NSRange(location: place, length: shown.utf16.count)
            passage.pieces[index].state = shown.isEmpty ? .removed : shown == original ? .original : .corrected
            passage.pieces[index].words =
                shown == original
                ? piece.words.map { word in
                    var moved = word
                    moved.range.location += place - piece.range.location
                    return moved
                } : []
            guard !shown.isEmpty else { continue }
            parts.append(shown)
            length = place + shown.utf16.count
        }
        passage.text = parts.joined(separator: " ")
        return passage
    }

    private static func headsMoved(_ passages: [Passage]) -> [Passage] {
        var moved = passages
        var turnIsShown = true
        for index in moved.indices {
            if !moved[index].continues {
                turnIsShown = !moved[index].isRemoved
            } else if !turnIsShown, !moved[index].isRemoved {
                moved[index].continues = false
                turnIsShown = true
            }
        }
        return moved
    }

    static func structure(of transcript: Transcript) -> [Passage] {
        var numbers: [String: Int] = [:]
        var passages: [Passage] = []
        var previous: (segment: Segment, voice: Voice?)?
        for (number, segment) in transcript.segments.enumerated() {
            let paragraphs = paragraphs(of: segment)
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
                        segment: number, paragraph: index, start: start, end: max(start, segment.end ?? start),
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

    static func labels(_ engine: [Voice: VoiceLabel], adding added: [VoiceLabel]) -> [Voice: VoiceLabel] {
        guard !added.isEmpty else { return engine }
        let first =
            engine.keys.compactMap { voice in
                if case .number(let number) = voice { number } else { nil }
            }.max() ?? 0
        var labels = engine
        for (offset, label) in added.enumerated() { labels[.number(first + offset + 1)] = label }
        return labels
    }

    static func labels(of transcript: Transcript) -> [Voice: VoiceLabel] {
        var numbers: [String: Int] = [:]
        var labels: [Voice: VoiceLabel] = [:]
        for segment in transcript.segments where !paragraphs(of: segment).isEmpty {
            guard let voice = voice(of: segment, numbers: &numbers), labels[voice] == nil,
                let label = VoiceLabel(of: segment)
            else { continue }
            labels[voice] = label
        }
        return labels
    }

    static func paragraphs(of segment: Segment) -> [Substring] {
        segment.text.split(whereSeparator: \.isNewline).map(trimmed).filter { !$0.isEmpty }
    }

    static func trimmed(_ paragraph: Substring) -> Substring {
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

    static func plainText(of passages: [Passage], names: VoiceNames = VoiceNames()) -> String {
        var lines: [String] = []
        for passage in passages where !passage.isRemoved {
            if !passage.continues, !lines.isEmpty { lines.append("") }
            if passage.hasHead {
                lines.append([passage.voiceName(names), passage.time].compactMap { $0 }.joined(separator: " · "))
            }
            lines.append(passage.text)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    func voiceName(_ names: VoiceNames) -> String? {
        voice.map(names.name)
    }

    var time: String? {
        start.map(Wording.position)
    }

    func spokenHead(_ names: VoiceNames) -> String {
        [voiceName(names), start.map(Wording.spokenLength)].compactMap { $0 }.joined(separator: ", ")
    }
}
