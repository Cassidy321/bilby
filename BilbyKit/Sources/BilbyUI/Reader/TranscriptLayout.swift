import AppKit

struct Turn: Equatable, Sendable {
    let range: NSRange
    let label: String
}

struct Place: Equatable, Sendable {
    let range: NSRange
    let start: TimeInterval?
    let canStartHere: Bool
}

struct TranscriptLayout {
    static let lineHeight: CGFloat = 1.6
    static let turnGap: CGFloat = 22
    static let paragraphGap: CGFloat = 8
    static let headGap: CGFloat = 0
    static let voiceGap: CGFloat = 8
    static let measure = 72

    let text: NSAttributedString
    let turns: [Turn]
    let places: [Place]
    let timeline: Timeline

    static var bodyFont: NSFont { .systemFont(ofSize: 14) }

    static var columnWidth: CGFloat {
        let zero = NSAttributedString(string: "0", attributes: [.font: bodyFont]).size().width
        return (zero * CGFloat(measure)).rounded(.up)
    }

    init(_ passages: [Passage], missing: [SoundGap] = []) {
        let text = NSMutableAttributedString()
        var turns: [Turn] = []
        var places: [Place] = []
        var sentences: [Sentence] = []
        var turnStart = 0
        var turnLabel: String?
        let lastStart = passages.compactMap(\.start).max()
        let late = missing.filter { $0.span.lowerBound > lastStart ?? .infinity }
        var ahead = missing.dropLast(late.count)[...]
        func closeTurn() {
            guard let label = turnLabel else { return }
            turns.append(Turn(range: NSRange(location: turnStart, length: text.length - turnStart), label: label))
            turnLabel = nil
        }
        for (index, said) in passages.enumerated() {
            var passage = said
            while let next = ahead.first, let start = passage.start, start >= next.span.lowerBound {
                closeTurn()
                text.append(Self.line(for: next, gap: text.length == 0 ? 0 : Self.turnGap))
                ahead.removeFirst()
                passage.continues = false
            }
            if !passage.continues { closeTurn() }
            let gap: CGFloat = text.length == 0 ? 0 : passage.continues ? Self.paragraphGap : Self.turnGap
            let start = text.length
            if !passage.continues {
                turnStart = start
                turnLabel = Self.label(of: passage)
            }
            if passage.hasHead {
                text.append(Self.head(of: passage, gap: gap))
            }
            let bodyStart = text.length
            text.append(
                Self.body(
                    passage.text, gap: passage.hasHead ? 0 : gap,
                    isLast: index == passages.count - 1 && late.isEmpty))
            places.append(
                Place(
                    range: NSRange(location: start, length: text.length - start), start: passage.start,
                    canStartHere: !passage.hasHead && passage.start != places.last?.start))
            for piece in passage.pieces { Self.add(piece, at: bodyStart, to: &sentences) }
        }
        closeTurn()
        for (index, sound) in late.enumerated() {
            text.append(Self.line(for: sound, gap: Self.turnGap, isLast: index == late.count - 1))
        }
        self.text = text
        self.turns = turns
        self.places = places
        timeline = Timeline(sentences)
    }

    private static func add(_ piece: Piece, at start: Int, to sentences: inout [Sentence]) {
        let range = NSRange(location: start + piece.range.location, length: piece.range.length)
        let words = piece.words.map {
            SpokenWord(start: $0.start, range: NSRange(location: start + $0.range.location, length: $0.range.length))
        }
        if let last = sentences.indices.last, sentences[last].segment == piece.segment {
            sentences[last].ranges.append(range)
            sentences[last].words += words
        } else {
            sentences.append(
                Sentence(segment: piece.segment, start: piece.start, end: piece.end, ranges: [range], words: words))
        }
    }

    func place(at location: Int) -> Place? {
        let next = places.partitioningIndex { $0.range.location > location }
        guard next > 0, places[next - 1].range.contains(location) else { return nil }
        return places[next - 1]
    }

    private static func line(for sound: SoundGap, gap: CGFloat, isLast: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacingBefore = gap
        let line = NSMutableAttributedString(TimeLink.text(RecordingText.missing(sound)))
        if !isLast { line.append(NSAttributedString(string: "\n")) }
        line.addAttributes(
            [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor(resource: .text2),
                .paragraphStyle: style,
                .missingSound: true,
            ], range: NSRange(location: 0, length: line.length))
        return line
    }

    private static func label(of passage: Passage) -> String {
        let opening = passage.text.count > 80 ? "\(passage.text.prefix(80))…" : passage.text
        let head = passage.spokenHead
        return head.isEmpty ? opening : localized("\(head): \(opening)")
    }

    private static func head(of passage: Passage, gap: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = gap
        style.paragraphSpacing = headGap
        let head = NSMutableAttributedString()
        if let voice = passage.voiceName {
            head.append(
                NSAttributedString(
                    string: voice,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                        .foregroundColor: NSColor(resource: .text),
                    ]))
        }
        if let time = passage.time {
            if head.length > 0 {
                head.append(
                    NSAttributedString(
                        string: "\u{00A0}", attributes: [.font: NSFont.systemFont(ofSize: 12), .kern: voiceGap - 3]))
            }
            let range = NSRange(location: head.length, length: time.utf16.count)
            head.append(
                NSAttributedString(
                    string: time,
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                        .foregroundColor: NSColor(resource: .text2),
                    ]))
            if let link = passage.start.flatMap(TimeLink.url) { head.addAttribute(.link, value: link, range: range) }
        }
        head.append(NSAttributedString(string: "\n"))
        head.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: head.length))
        return head
    }

    private static func body(_ text: String, gap: CGFloat, isLast: Bool) -> NSAttributedString {
        let font = bodyFont
        let natural = font.ascender - font.descender + font.leading
        let style = NSMutableParagraphStyle()
        style.lineSpacing = font.pointSize * lineHeight - natural
        style.paragraphSpacingBefore = gap
        return NSAttributedString(
            string: isLast ? text : text + "\n",
            attributes: [.font: font, .foregroundColor: NSColor(resource: .text), .paragraphStyle: style])
    }
}

extension NSAttributedString.Key {
    static let missingSound = NSAttributedString.Key("bilby.missingSound")
}

extension RandomAccessCollection {
    func partitioningIndex(where isAfter: (Element) -> Bool) -> Index {
        var (low, high) = (startIndex, endIndex)
        while low < high {
            let middle = index(low, offsetBy: distance(from: low, to: high) / 2)
            if isAfter(self[middle]) { high = middle } else { low = index(after: middle) }
        }
        return low
    }
}
