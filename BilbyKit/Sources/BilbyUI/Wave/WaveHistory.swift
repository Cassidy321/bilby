import Foundation

struct WaveHistory: Equatable, Sendable {
    struct Bar: Equatable, Sendable {
        var voice: Double?
        var call: Double?

        static let absent = Bar()
        static let silent = Bar(voice: 0, call: 0)

        var resting: Bar { Bar(voice: voice.map { _ in 0 }, call: call.map { _ in 0 }) }

        func louder(than other: Bar) -> Bar {
            Bar(voice: Self.louder(voice, other.voice), call: Self.louder(call, other.call))
        }

        private static func louder(_ one: Double?, _ other: Double?) -> Double? {
            guard let one else { return other }
            guard let other else { return one }
            return max(one, other)
        }
    }

    struct Position: Equatable, Sendable {
        let slot: Int
        let progress: Double
    }

    static let period: TimeInterval = 0.095
    static let defaultCapacity = 384

    let capacity: Int
    private(set) var latest = Bar.absent
    private var first = Bar.absent
    private(set) var stoppedAt: Date?
    private var origin: Date?
    private var newest = 0
    private var bars: [Bar]

    init(capacity: Int = Self.defaultCapacity) {
        self.capacity = max(capacity, 1)
        bars = Array(repeating: .absent, count: self.capacity)
    }

    var isEmpty: Bool { origin == nil }

    var isStopped: Bool { stoppedAt != nil }

    mutating func record(voice: Double?, call: Double?, at time: Date) {
        guard !isStopped else { return }
        let level = Bar(voice: SoundLevel.normalized(voice), call: SoundLevel.normalized(call))
        guard let origin else {
            origin = time
            newest = 0
            bars[0] = level
            first = level
            latest = level
            return
        }
        let slot = Self.slot(at: time, from: origin)
        if slot > newest {
            for skipped in max(newest + 1, slot - capacity + 1)..<slot {
                bars[index(of: skipped)] = latest.resting
            }
            bars[index(of: slot)] = level
            newest = slot
        } else {
            bars[index(of: newest)] = bars[index(of: newest)].louder(than: level)
        }
        latest = level
    }

    mutating func stop(at time: Date) {
        guard !isStopped else { return }
        stoppedAt = time
    }

    func position(at time: Date) -> Position? {
        guard let origin else { return nil }
        let elapsed = max(min(time, stoppedAt ?? time).timeIntervalSince(origin), 0) / Self.period
        let slot = elapsed.rounded(.down)
        return Position(slot: Int(slot), progress: elapsed - slot)
    }

    func bar(_ slot: Int) -> Bar? {
        guard !isEmpty, slot > newest - capacity else { return nil }
        if slot < 0 { return first.resting }
        return slot > newest ? latest.resting : bars[index(of: slot)]
    }

    func loudest(during span: TimeInterval, before time: Date) -> Bar? {
        guard let end = position(at: time)?.slot else { return nil }
        let count = max(Int((span / Self.period).rounded(.up)), 1)
        let found = (end - count..<end).compactMap(bar)
        guard let first = found.first else { return bar(end)?.resting }
        return found.dropFirst().reduce(first) { $0.louder(than: $1) }
    }

    private static func slot(at time: Date, from origin: Date) -> Int {
        Int((time.timeIntervalSince(origin) / period).rounded(.down))
    }

    private func index(of slot: Int) -> Int {
        slot % capacity
    }
}
