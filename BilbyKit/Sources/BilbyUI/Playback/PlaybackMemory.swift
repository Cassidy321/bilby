import Foundation

struct PlaybackMemory {
    static let positionsKey = "playbackPositions"
    static let rateKey = "playbackRate"
    static let volumeKey = "playbackVolume"
    static let rates: [Double] = [0.75, 1, 1.25, 1.5, 2]

    let defaults: UserDefaults

    var rate: Double {
        let kept = defaults.double(forKey: Self.rateKey)
        return Self.rates.contains(kept) ? kept : 1
    }

    func keep(rate: Double) {
        defaults.set(rate, forKey: Self.rateKey)
    }

    var volume: Double {
        guard let kept = defaults.object(forKey: Self.volumeKey) as? Double, kept.isFinite else { return 1 }
        return min(max(kept, 0), 1)
    }

    func keep(volume: Double) {
        defaults.set(volume, forKey: Self.volumeKey)
    }

    func position(of id: UUID) -> TimeInterval {
        positions[id.uuidString] ?? 0
    }

    func keep(_ position: TimeInterval, of id: UUID) {
        var kept = positions
        guard position != kept[id.uuidString] ?? 0 else { return }
        kept[id.uuidString] = position > 0 ? position : nil
        defaults.set(kept, forKey: Self.positionsKey)
    }

    func forget(_ ids: [UUID]) {
        let erased = Set(ids.map(\.uuidString))
        let kept = positions
        guard !erased.isDisjoint(with: kept.keys) else { return }
        defaults.set(kept.filter { !erased.contains($0.key) }, forKey: Self.positionsKey)
    }

    private var positions: [String: TimeInterval] {
        defaults.dictionary(forKey: Self.positionsKey) as? [String: TimeInterval] ?? [:]
    }
}
