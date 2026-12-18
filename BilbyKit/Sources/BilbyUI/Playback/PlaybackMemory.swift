import Foundation

struct PlaybackMemory {
    static let positionsKey = "playbackPositions"
    static let ratesKey = "playbackRates"
    static let volumeKey = "playbackVolume"
    static let rates: [Double] = [0.75, 1, 1.25, 1.5, 2]

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.removeObject(forKey: "playbackRate")
    }

    var volume: Double {
        guard let kept = defaults.object(forKey: Self.volumeKey) as? Double, kept.isFinite else { return 1 }
        return min(max(kept, 0), 1)
    }

    func keep(volume: Double) {
        defaults.set(volume, forKey: Self.volumeKey)
    }

    func position(of id: UUID) -> TimeInterval {
        kept(Self.positionsKey)[id.uuidString] ?? 0
    }

    func keep(_ position: TimeInterval, of id: UUID) {
        keep(position > 0 ? position : nil, of: id, in: Self.positionsKey)
    }

    func rate(of id: UUID) -> Double {
        let kept = kept(Self.ratesKey)[id.uuidString] ?? 1
        return Self.rates.contains(kept) ? kept : 1
    }

    func keep(rate: Double, of id: UUID) {
        keep(rate != 1 ? rate : nil, of: id, in: Self.ratesKey)
    }

    func forget(_ ids: [UUID]) {
        let erased = Set(ids.map(\.uuidString))
        for key in [Self.positionsKey, Self.ratesKey] {
            let kept = kept(key)
            guard !erased.isDisjoint(with: kept.keys) else { continue }
            defaults.set(kept.filter { !erased.contains($0.key) }, forKey: key)
        }
    }

    private func keep(_ value: Double?, of id: UUID, in key: String) {
        var kept = kept(key)
        guard kept[id.uuidString] != value else { return }
        kept[id.uuidString] = value
        defaults.set(kept, forKey: key)
    }

    private func kept(_ key: String) -> [String: Double] {
        defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
    }
}
