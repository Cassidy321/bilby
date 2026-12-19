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
    var body = NSRange()
    var mark = NSRange()
    var isRemoved = false
    var isCorrected = false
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
    private(set) var passages: [Passage] = []
    private(set) var missing: [SoundGap] = []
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
        let style = TranscriptStyle()
        var shownNames: [Voice: String] = [:]
        var turns: [Turn] = []
        var places: [Place] = []
        var heads: [Head] = []
        var sentences: [Sentence] = []
        var turnStart = 0
        var turnPassage: Passage?
        var shown: [Passage] = []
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
            let isLast = index == passages.count - 1 && late.isEmpty
            shown.append(passage)
            if passage.isRemoved {
                text.append(Self.removed(index, gap: gap, isLast: isLast, style: style))
                places.append(
                    Place(
                        range: NSRange(location: start, length: text.length - start), voice: passage.voice,
                        start: passage.start, canStartHere: false, isRemoved: true))
                continue
            }
            if !passage.continues {
                turnStart = start
                turnPassage = passage
            }
            var mark = NSRange()
            if passage.hasHead {
                let name = passage.voice.map { voice in
                    if let name = shownNames[voice] { return name }
                    let name = names.name(of: voice)
                    shownNames[voice] = name
                    return name
                }
                let head = Self.head(of: passage, named: name, gap: gap, marked: passage.isCorrected, style: style)
                if let voice = passage.voice, let name = name?.utf16.count {
                    heads.append(
                        Head(
                            voice: voice, name: NSRange(location: start, length: name),
                            line: NSRange(location: start, length: head.length - 1)))
                }
                if passage.isCorrected {
                    mark = NSRange(location: start + head.length - 1 - style.markLength, length: style.markLength)
                }
                text.append(head)
            }
            let bodyStart = text.length
            if passage.isCorrected, !passage.hasHead {
                mark = NSRange(location: bodyStart + passage.text.utf16.count + 1, length: style.markLength)
            }
            text.append(
                Self.body(
                    passage.text, gap: passage.hasHead ? 0 : gap, isLast: isLast,
                    marked: passage.isCorrected && !passage.hasHead, style: style))
            places.append(
                Place(
                    range: NSRange(location: start, length: text.length - start), voice: passage.voice,
                    start: passage.start,
                    canStartHere: !passage.hasHead && passage.start != places.last(where: { !$0.isRemoved })?.start,
                    body: NSRange(location: bodyStart, length: passage.text.utf16.count), mark: mark,
                    isCorrected: passage.isCorrected))
            for piece in passage.pieces where piece.state != .removed { Self.add(piece, at: bodyStart, to: &sentences) }
        }
        closeTurn()
        for (index, sound) in late.enumerated() {
            text.append(Self.line(for: sound, gap: Self.turnGap, isLast: index == late.count - 1))
        }
        self.text = text
        self.names = names
        self.passages = shown
        self.missing = missing
        self.turns = turns
        self.places = places
        self.heads = heads
        timeline = Timeline(sentences)
        version = UUID()
    }

    func changes(from shown: TranscriptLayout) -> [Patch]? {
        guard shown.passages.count == passages.count, shown.places.count == places.count, shown.names == names,
            shown.missing == missing
        else { return nil }
        return passages.indices.compactMap { index in
            guard passages[index] != shown.passages[index] else { return nil }
            return Patch(range: shown.places[index].range, text: text.attributedSubstring(from: places[index].range))
        }
    }

    var hasCorrectedPlaces: Bool {
        places.contains(where: \.isCorrected)
    }

    var correctedCount: Int {
        passages.count { $0.isCorrected || $0.isRemoved }
    }

    var givenCount: Int {
        passages.indices.count { index in
            let passage = passages[index]
            return passage.isGiven && (index == 0 || !passage.continues || !passages[index - 1].isGiven)
        }
    }

    func turn(at place: Int) -> Range<Int>? {
        guard passages.indices.contains(place) else { return nil }
        var end = place + 1
        while end < passages.count, passages[end].continues { end += 1 }
        return place..<end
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
            text: renamed, names: names, passages: passages, missing: missing, turns: turns, places: places,
            heads: heads, timeline: timeline.shifted(by: shift))
        for index in layout.turns.indices { layout.turns[index].range = shift(turns[index].range) }
        for index in layout.places.indices {
            layout.places[index].range = shift(places[index].range)
            layout.places[index].body = shift(places[index].body)
            layout.places[index].mark = shift(places[index].mark)
        }
        for index in layout.heads.indices {
            layout.heads[index].name = shift(heads[index].name)
            layout.heads[index].line = shift(heads[index].line)
        }
        layout.renames = (version, changes)
        return layout
    }

    private init(
        text: NSAttributedString, names: VoiceNames, passages: [Passage], missing: [SoundGap], turns: [Turn],
        places: [Place], heads: [Head], timeline: Timeline
    ) {
        self.text = text
        self.names = names
        self.passages = passages
        self.missing = missing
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
        placeIndex(at: location).map { places[$0] }
    }

    func placeIndex(at location: Int) -> Int? {
        let next = places.partitioningIndex { $0.range.location > location }
        guard next > 0, places[next - 1].range.contains(location) else { return nil }
        return next - 1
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

    static var correctedWord: String { localized("corrected") }

    static func bodyAttributes(gap: CGFloat) -> [NSAttributedString.Key: Any] {
        TranscriptStyle().body(gap: gap)
    }

    private static func removed(_ index: Int, gap: CGFloat, isLast: Bool, style: TranscriptStyle) -> NSAttributedString
    {
        let line = NSMutableAttributedString(string: style.removedLead, attributes: style.small(gap: gap))
        var putBack = style.small(gap: gap)
        putBack[.underlineStyle] = NSUnderlineStyle.single.rawValue
        putBack[.underlineColor] = style.faint
        putBack[.putBack] = index
        putBack[.cursor] = NSCursor.pointingHand
        line.append(NSAttributedString(string: style.putBack, attributes: putBack))
        if !isLast { line.append(NSAttributedString(string: "\n", attributes: style.small(gap: gap))) }
        return line
    }

    private static func head(
        of passage: Passage, named name: String?, gap: CGFloat, marked: Bool, style: TranscriptStyle
    ) -> NSAttributedString {
        let paragraph = style.head(gap: gap)
        let head = NSMutableAttributedString()
        if let voice = name {
            head.append(NSAttributedString(string: voice, attributes: style.name(paragraph)))
        }
        if let time = passage.time {
            if head.length > 0 { head.append(NSAttributedString(string: "\u{00A0}", attributes: style.gap(paragraph))) }
            var attributes = style.time(paragraph)
            if let link = passage.start.flatMap(TimeLink.url) { attributes[.link] = link }
            head.append(NSAttributedString(string: time, attributes: attributes))
        }
        if marked { head.append(style.mark(paragraph)) }
        head.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
        return head
    }

    private static func body(
        _ text: String, gap: CGFloat, isLast: Bool, marked: Bool, style: TranscriptStyle
    ) -> NSAttributedString {
        let attributes = style.body(gap: gap)
        let body = NSMutableAttributedString(string: text, attributes: attributes)
        if marked, let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
            body.append(style.mark(paragraph))
        }
        if !isLast { body.append(NSAttributedString(string: "\n", attributes: attributes)) }
        return body
    }
}

private final class TranscriptStyle {
    let removedLead = "\(localized("Passage removed")) · "
    let putBack = localized("Put Back")
    let faint = NSColor(resource: .text3)
    private let ink = NSColor(resource: .text)
    private let quiet = NSColor(resource: .text2)
    private let bodyFont = TranscriptLayout.bodyFont
    private let nameFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private let smallFont = NSFont.systemFont(ofSize: 12)
    private let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private let corrected = TranscriptLayout.correctedWord
    var markLength: Int { corrected.utf16.count }
    private var heads: [CGFloat: NSParagraphStyle] = [:]
    private var bodies: [CGFloat: [NSAttributedString.Key: Any]] = [:]
    private var smalls: [CGFloat: [NSAttributedString.Key: Any]] = [:]

    func head(gap: CGFloat) -> NSParagraphStyle {
        if let style = heads[gap] { return style }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = gap
        style.paragraphSpacing = TranscriptLayout.headGap
        heads[gap] = style
        return style
    }

    func body(gap: CGFloat) -> [NSAttributedString.Key: Any] {
        if let attributes = bodies[gap] { return attributes }
        let natural = bodyFont.ascender - bodyFont.descender + bodyFont.leading
        let style = NSMutableParagraphStyle()
        style.lineSpacing = bodyFont.pointSize * TranscriptLayout.lineHeight - natural
        style.paragraphSpacingBefore = gap
        let attributes: [NSAttributedString.Key: Any] = [
            .font: bodyFont, .foregroundColor: ink, .paragraphStyle: style,
        ]
        bodies[gap] = attributes
        return attributes
    }

    func small(gap: CGFloat) -> [NSAttributedString.Key: Any] {
        if let attributes = smalls[gap] { return attributes }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = gap
        let attributes: [NSAttributedString.Key: Any] = [
            .font: smallFont, .foregroundColor: faint, .paragraphStyle: style, .uncopied: true,
        ]
        smalls[gap] = attributes
        return attributes
    }

    func name(_ paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: nameFont, .foregroundColor: ink, .paragraphStyle: paragraph]
    }

    func time(_ paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: timeFont, .foregroundColor: quiet, .paragraphStyle: paragraph]
    }

    func gap(_ paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: smallFont, .kern: TranscriptLayout.voiceGap - 3, .paragraphStyle: paragraph]
    }

    func mark(_ paragraph: NSParagraphStyle) -> NSAttributedString {
        var space = gap(paragraph)
        space[.kern] = TranscriptLayout.voiceGap
        space[.uncopied] = true
        let mark = NSMutableAttributedString(string: "\u{00A0}", attributes: space)
        mark.append(
            NSAttributedString(
                string: corrected,
                attributes: [.font: smallFont, .foregroundColor: quiet, .paragraphStyle: paragraph, .uncopied: true]))
        return mark
    }
}

struct Rename: Equatable, Sendable {
    let range: NSRange
    let name: String
}

struct Patch {
    let range: NSRange
    let text: NSAttributedString
}

struct Shift {
    private let ends: [Int]
    private let moves: [Int]

    init(_ changes: [Rename]) {
        self.init(changes.map { ($0.range, $0.name.utf16.count) })
    }

    init(_ changes: [Patch]) {
        self.init(changes.map { ($0.range, $0.text.length) })
    }

    private init(_ changes: [(range: NSRange, length: Int)]) {
        ends = changes.map(\.range.upperBound)
        var total = 0
        moves = changes.map { change in
            total += change.length - change.range.length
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
    static let uncopied = NSAttributedString.Key("bilby.uncopied")
    static let putBack = NSAttributedString.Key("bilby.putBack")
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
