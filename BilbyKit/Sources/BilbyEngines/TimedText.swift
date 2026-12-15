import BilbyCore
import Foundation

struct TimedText {
    private static let wordsToSkip = 3
    private static let closing = Set(".,;:!?…»”)]}%。、，！？」』")
    private static let gluedClosing = Set("\"'’")

    private struct Run {
        let key: String
        let end: String.Index
    }

    private let text: String
    private let runs: [Run]

    init(_ text: String) {
        self.text = text
        runs = Self.runs(in: text)
    }

    func split(at words: [Word], apart silence: TimeInterval) -> [Segment] {
        var pieces: [(start: String.Index, words: [Word])] = []
        var next = 0
        var unread = 0
        var lastCut = 0
        let spoken = words.map { Self.runs(in: $0.text).map(\.key) }
        for (index, word) in words.enumerated() {
            let keys = spoken[index]
            let following = index + 1 < spoken.count ? spoken[index + 1].first : nil
            let found = position(of: keys, before: following, from: next, skipping: unread + Self.wordsToSkip)
            if let last = pieces.last?.words.last, word.start - last.end > silence {
                let cut = max(lastCut, min(next + unread, found ?? runs.count))
                guard cut < runs.count else { continue }
                lastCut = cut
                pieces.append((cut == 0 ? text.startIndex : closingEnd(after: runs[cut - 1].end), []))
            } else if pieces.isEmpty {
                pieces.append((text.startIndex, []))
            }
            pieces[pieces.count - 1].words.append(word)
            next = found.map { $0 + keys.count } ?? next
            unread = found == nil ? unread + keys.count : 0
        }
        let ends = pieces.dropFirst().map(\.start) + [text.endIndex]
        return zip(pieces, ends).compactMap { piece, end in
            guard let first = piece.words.first, let last = piece.words.last else { return nil }
            return Segment(
                start: first.start, end: max(first.start, last.end),
                text: text[piece.start..<end].trimmingCharacters(in: .whitespaces), words: piece.words)
        }
        .filter { !$0.text.isEmpty }
    }

    private func position(of keys: [String], before following: String?, from start: Int, skipping: Int) -> Int? {
        let last = min(start + skipping, runs.count - keys.count)
        guard let first = keys.first, start <= last else { return nil }
        return (start...last).first { position in
            let end = position + keys.count
            let isConfirmed =
                position == start || following == nil || (end < runs.count && runs[end].key == following)
            return runs[position].key == first && isConfirmed
                && zip(runs[position...], keys).allSatisfy { $0.key == $1 }
        }
    }

    private func closingEnd(after index: String.Index) -> String.Index {
        var end = index
        var cursor = index
        while cursor < text.endIndex {
            let character = text[cursor]
            let closes =
                Self.closing.contains(character) || (cursor == end && Self.gluedClosing.contains(character))
            guard closes || character.isWhitespace else { break }
            cursor = text.index(after: cursor)
            if closes { end = cursor }
        }
        return end
    }

    private static func runs(in text: String) -> [Run] {
        var runs: [Run] = []
        var start: String.Index?
        func close(at end: String.Index) {
            guard let opened = start else { return }
            let key = text[opened..<end].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            runs.append(Run(key: key, end: end))
            start = nil
        }
        for index in text.indices {
            let character = text[index]
            guard character.isLetter || character.isNumber else {
                close(at: index)
                continue
            }
            let standsAlone = character.unicodeScalars.contains { $0.value >= 0x0E00 }
            if standsAlone { close(at: index) }
            start = start ?? index
            if standsAlone { close(at: text.index(after: index)) }
        }
        close(at: text.endIndex)
        return runs
    }
}
