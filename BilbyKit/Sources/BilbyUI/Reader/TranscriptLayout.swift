import AppKit

struct Turn: Equatable, Sendable {
    var range: NSRange
    let voice: Voice?
    let start: TimeInterval?
    let opening: String

    func label(_ names: VoiceNames) -> String {
        let head = [voice.map(names.name), start.map(Wording.spokenLength)].compactMap { $0 }.joined(separator: ", ")
        return head.isEmpty ? opening : localized("\(head): \(opening)")
    }
}

struct Head: Equatable, Sendable {
    let voice: Voice
    var name: NSRange
    var line: NSRange
}

struct Place: Equatable, Sendable {
    var range: NSRange
    let voice: Voice?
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
    let names: VoiceNames
    private(set) var turns: [Turn]
    private(set) var places: [Place]
    private(set) var heads: [Head]
    private(set) var timeline: Timeline
    let version: UUID
    private(set) var renames: (from: UUID, changes: [Rename])?

    static var bodyFont: NSFont { .systemFont(ofSize: 14) }

    static var columnWidth: CGFloat {
        let zero = NSAttributedString(string: "0", attributes: [.font: bodyFont]).size().width
        return (zero * CGFloat(measure)).rounded(.up)
    }

    init(_ passages: [Passage], missing: [SoundGap] = [], names: VoiceNames = VoiceNames()) {
        let text = NSMutableAttributedString()
        var turns: [Turn] = []
        var places: [Place] = []
        var heads: [Head] = []
        var sentences: [Sentence] = []
        var turnStart = 0
        var turnPassage: Passage?
        let lastStart = passages.compactMap(\.start).max()
        let late = missing.filter { $0.span.lowerBound > lastStart ?? .infinity }
        var ahead = missing.dropLast(late.count)[...]
        func closeTurn() {
            guard let passage = turnPassage else { return }
            turns.append(
                Turn(
                    range: NSRange(location: turnStart, length: text.length - turnStart), voice: passage.voice,
                    start: passage.start, opening: Self.opening(of: passage)))
            turnPassage = nil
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
                turnPassage = passage
            }
            if passage.hasHead {
                let head = Self.head(of: passage, named: passage.voiceName(names), gap: gap)
                if let voice = passage.voice {
                    let name = names.name(of: voice).utf16.count
                    heads.append(
                        Head(
                            voice: voice, name: NSRange(location: start, length: name),
                            line: NSRange(location: start, length: head.length - 1)))
                }
                text.append(head)
            }
            let bodyStart = text.length
            text.append(
                Self.body(
                    passage.text, gap: passage.hasHead ? 0 : gap,
                    isLast: index == passages.count - 1 && late.isEmpty))
            places.append(
                Place(
                    range: NSRange(location: start, length: text.length - start), voice: passage.voice,
                    start: passage.start,
                    canStartHere: !passage.hasHead && passage.start != places.last?.start))
            for piece in passage.pieces { Self.add(piece, at: bodyStart, to: &sentences) }
        }
        closeTurn()
        for (index, sound) in late.enumerated() {
            text.append(Self.line(for: sound, gap: Self.turnGap, isLast: index == late.count - 1))
        }
        self.text = text
        self.names = names
        self.turns = turns
        self.places = places
        self.heads = heads
        timeline = Timeline(sentences)
        version = UUID()
    }

    func renamed(_ names: VoiceNames) -> TranscriptLayout {
        let shown = text.string as NSString
        let changes = heads.compactMap { head -> Rename? in
            let name = names.name(of: head.voice)
            return shown.substring(with: head.name) == name ? nil : Rename(range: head.name, name: name)
        }
        let renamed = NSMutableAttributedString(attributedString: text)
        for change in changes.reversed() { renamed.replaceCharacters(in: change.range, with: change.name) }
        let shift = Shift(changes)
        var layout = TranscriptLayout(
            text: renamed, names: names, turns: turns, places: places, heads: heads,
            timeline: timeline.shifted(by: shift))
        for index in layout.turns.indices { layout.turns[index].range = shift(turns[index].range) }
        for index in layout.places.indices { layout.places[index].range = shift(places[index].range) }
        for index in layout.heads.indices {
            layout.heads[index].name = shift(heads[index].name)
            layout.heads[index].line = shift(heads[index].line)
        }
        layout.renames = (version, changes)
        return layout
    }

    private init(
        text: NSAttributedString, names: VoiceNames, turns: [Turn], places: [Place], heads: [Head], timeline: Timeline
    ) {
        self.text = text
        self.names = names
        self.turns = turns
        self.places = places
        self.heads = heads
        self.timeline = timeline
        version = UUID()
    }

    func head(at location: Int) -> Head? {
        let next = heads.partitioningIndex { $0.line.location > location }
        guard next > 0, heads[next - 1].line.contains(location) || heads[next - 1].line.upperBound == location
        else { return nil }
        return heads[next - 1]
    }

    func head(of place: Place) -> Head? {
        let next = heads.partitioningIndex { $0.line.location > place.range.location }
        guard next > 0, heads[next - 1].voice == place.voice else { return nil }
        return heads[next - 1]
    }

    var hintedHeads: [Head] {
        var seen = Set<Voice>()
        return heads.filter { head in
            let root = names.root(of: head.voice)
            guard seen.insert(root).inserted, !names.isNamed(head.voice), case .number = root else { return false }
            return true
        }
    }

    func turnCount(of voice: Voice) -> Int {
        let root = names.root(of: voice)
        return heads.count(where: { names.root(of: $0.voice) == root })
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

    private static func opening(of passage: Passage) -> String {
        passage.text.count > 80 ? "\(passage.text.prefix(80))…" : passage.text
    }

    private static func head(of passage: Passage, named name: String?, gap: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = gap
        style.paragraphSpacing = headGap
        let head = NSMutableAttributedString()
        if let voice = name {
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

struct Rename: Equatable, Sendable {
    let range: NSRange
    let name: String
}

struct Shift {
    private let ends: [Int]
    private let moves: [Int]

    init(_ changes: [Rename]) {
        ends = changes.map(\.range.upperBound)
        var total = 0
        moves = changes.map { change in
            total += change.name.utf16.count - change.range.length
            return total
        }
    }

    func callAsFunction(_ location: Int) -> Int {
        let done = ends.partitioningIndex { $0 > location }
        return location + (done > 0 ? moves[done - 1] : 0)
    }

    func callAsFunction(_ range: NSRange) -> NSRange {
        let start = self(range.location)
        return NSRange(location: start, length: self(range.upperBound) - start)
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
