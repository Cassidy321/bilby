import Foundation

struct SpokenWord: Equatable, Sendable {
    let start: TimeInterval
    var range: NSRange
}

struct Sentence: Equatable, Sendable {
    let segment: Int
    let start: TimeInterval
    let end: TimeInterval
    var ranges: [NSRange]
    var words: [SpokenWord]
}

struct Mark: Equatable, Sendable {
    let ranges: [NSRange]
    let word: NSRange?

    var focus: NSRange {
        word ?? ranges.dropFirst().reduce(ranges.first ?? NSRange()) { $0.union($1) }
    }
}

struct Timeline: Sendable {
    private struct Change {
        let time: TimeInterval
        let sentence: Int
    }

    let sentences: [Sentence]
    private let changes: [Change]

    init(_ sentences: [Sentence]) {
        self.sentences = sentences
        let order = sentences.indices.sorted { (sentences[$0].start, $0) < (sentences[$1].start, $1) }
        let times = Set(sentences.flatMap { [$0.start, $0.end] }).sorted()
        var waiting = order[...]
        var spoken: [Int] = []
        var changes: [Change] = []
        for time in times {
            spoken.removeAll { sentences[$0].end <= time }
            while let next = waiting.first, sentences[next].start <= time {
                spoken.append(next)
                waiting.removeFirst()
            }
            if let latest = spoken.last, latest != changes.last?.sentence {
                changes.append(Change(time: time, sentence: latest))
            }
        }
        self.changes = changes
    }

    func shifted(by shift: Shift) -> Timeline {
        Timeline(
            sentences.map { sentence in
                var moved = sentence
                moved.ranges = sentence.ranges.map { shift($0) }
                moved.words = sentence.words.map { SpokenWord(start: $0.start, range: shift($0.range)) }
                return moved
            })
    }

    func mark(at time: TimeInterval) -> Mark? {
        sentence(at: time).map { sentence in
            Mark(ranges: sentence.ranges, word: sentence.words.last { $0.start <= time }?.range)
        }
    }

    func nextChange(after time: TimeInterval) -> TimeInterval? {
        let next = changes.partitioningIndex { $0.time > time }
        let word = sentence(at: time)?.words.first { $0.start > time }?.start
        return [word, next < changes.count ? changes[next].time : nil].compactMap { $0 }.min()
    }

    private func sentence(at time: TimeInterval) -> Sentence? {
        let next = changes.partitioningIndex { $0.time > time }
        return next > 0 ? sentences[changes[next - 1].sentence] : nil
    }
}
