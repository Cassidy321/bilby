import BilbyCore
import Foundation

struct CorrectedLines {
    private let segments: [Segment]
    private let corrections: [Int: [String]]

    init(_ transcript: Transcript, corrections: [Int: String]) {
        segments = transcript.segments
        var lines: [Int: [String]] = [:]
        for (index, text) in corrections where transcript.segments.indices.contains(index) {
            lines[index] = Self.lines(of: text, count: Self.engineLines(of: transcript.segments[index]).count)
        }
        self.corrections = lines
    }

    func isCorrected(_ segment: Int) -> Bool {
        corrections[segment] != nil
    }

    func line(_ paragraph: Int, of segment: Int) -> String {
        let lines = lines(of: segment)
        return lines.indices.contains(paragraph) ? lines[paragraph] : ""
    }

    func lines(of segment: Int) -> [String] {
        corrections[segment] ?? (segments.indices.contains(segment) ? Self.engineLines(of: segments[segment]) : [])
    }

    func text(of segment: Int, with lines: [String]) -> String? {
        guard segments.indices.contains(segment), lines != Self.engineLines(of: segments[segment]) else { return nil }
        return lines.allSatisfy(\.isEmpty) ? "" : lines.joined(separator: "\n")
    }

    static func engineLines(of segment: Segment) -> [String] {
        Passage.paragraphs(of: segment).map(String.init)
    }

    private static func lines(of text: String, count: Int) -> [String] {
        guard count > 0 else { return [] }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { String(Passage.trimmed($0)) }
        guard lines.count != count else { return lines }
        let joined = lines.filter { !$0.isEmpty }.joined(separator: " ")
        return [joined] + Array(repeating: "", count: count - 1)
    }
}

enum Correction {
    static func cleaned(_ typed: String) -> String {
        tokens(of: typed).joined(separator: " ")
    }

    private static func separates(_ character: Character) -> Bool {
        (character.isWhitespace || character.isNewline) && character != "\u{00A0}" && character != "\u{202F}"
    }

    static func pieceTexts(of passage: Passage, typed: String) -> [Int: String] {
        let shown = passage.pieces.indices.filter { passage.pieces[$0].state != .removed }
        let olds = shown.map { (passage.text as NSString).substring(with: passage.pieces[$0].range) }
        let new = cleaned(typed)
        guard shown.count > 1 else {
            guard let only = shown.first ?? passage.pieces.indices.first, olds.first.map(cleaned) != new else {
                return [:]
            }
            return [only: new]
        }
        let oldTokens = olds.enumerated().flatMap { place, text in tokens(of: text).map { ($0, place) } }
        let newTokens = tokens(of: new)
        let difference = newTokens.difference(from: oldTokens.map(\.0))
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var kept = Array(repeating: [String](), count: olds.count)
        var changed = Set<Int>()
        var hunkPieces = Set<Int>()
        var hunk: [String] = []
        var lastKept: Int?
        func flush() {
            guard !hunk.isEmpty || !hunkPieces.isEmpty else { return }
            let target = hunkPieces.min() ?? lastKept ?? 0
            kept[target] += hunk
            changed.insert(target)
            changed.formUnion(hunkPieces)
            hunk = []
            hunkPieces = []
        }
        var (old, next) = (0, 0)
        while old < oldTokens.count || next < newTokens.count {
            if old < oldTokens.count, removed.contains(old) {
                hunkPieces.insert(oldTokens[old].1)
                old += 1
            } else if next < newTokens.count, inserted.contains(next) {
                hunk.append(newTokens[next])
                next += 1
            } else if old < oldTokens.count, next < newTokens.count {
                flush()
                kept[oldTokens[old].1].append(newTokens[next])
                lastKept = oldTokens[old].1
                old += 1
                next += 1
            } else {
                break
            }
        }
        flush()
        var texts: [Int: String] = [:]
        for place in changed.sorted() {
            let text = kept[place].joined(separator: " ")
            if text != cleaned(olds[place]) { texts[shown[place]] = text }
        }
        return texts
    }

    private static func tokens(of text: String) -> [String] {
        text.split(whereSeparator: separates).map(String.init)
    }

    static func segmentTexts(
        _ pieceTexts: [Int: String], of passage: Passage, lines: CorrectedLines
    ) -> [Int: String?] {
        var changed: [Int: [String]] = [:]
        for (index, text) in pieceTexts {
            let piece = passage.pieces[index]
            var segmentLines = changed[piece.segment] ?? lines.lines(of: piece.segment)
            guard segmentLines.indices.contains(piece.paragraph) else { continue }
            segmentLines[piece.paragraph] = text
            changed[piece.segment] = segmentLines
        }
        return changed.reduce(into: [:]) { texts, change in
            texts[change.key] = .some(lines.text(of: change.key, with: change.value))
        }
    }

    static func restored(_ passage: Passage, lines: CorrectedLines, engine: [Segment]) -> [Int: String?] {
        var changed: [Int: [String]] = [:]
        for piece in passage.pieces where engine.indices.contains(piece.segment) {
            var segmentLines = changed[piece.segment] ?? lines.lines(of: piece.segment)
            let original = CorrectedLines.engineLines(of: engine[piece.segment])
            guard segmentLines.indices.contains(piece.paragraph), original.indices.contains(piece.paragraph) else {
                continue
            }
            segmentLines[piece.paragraph] = original[piece.paragraph]
            changed[piece.segment] = segmentLines
        }
        return changed.reduce(into: [:]) { texts, change in
            texts[change.key] = .some(lines.text(of: change.key, with: change.value))
        }
    }
}
