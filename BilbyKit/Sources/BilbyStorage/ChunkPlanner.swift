import Foundation

public enum ChunkPlanner {
    public static let margin = 0.9
    static let farthestCut: TimeInterval = 30

    static func reach(limit: Int?) -> TimeInterval {
        guard let limit else { return farthestCut }
        let spare = Double(limit) * (1 - margin) * 8 / Double(AudioFormat.upload.bitRate)
        return min(farthestCut, spare / 3)
    }

    public static func targetCuts(duration: TimeInterval, size: Int, limit: Int?) -> [TimeInterval] {
        guard let limit, limit > 0, Double(size) > Double(limit) * margin, duration > 0 else { return [] }
        let count = Int((Double(size) / (Double(limit) * margin)).rounded(.up))
        return (1..<count).map { duration * Double($0) / Double(count) }
    }

    public static func ranges(duration: TimeInterval, cuts: [TimeInterval]) -> [ClosedRange<TimeInterval>] {
        let bounds = [0] + cuts.sorted() + [duration]
        return zip(bounds, bounds.dropFirst()).map { $0...$1 }
    }
}
