import CoreGraphics
import Foundation

enum WaveSize {
    static let bar: CGFloat = 6
    static let gap: CGFloat = 4
    static let step = bar + gap
    static let height: CGFloat = 132
    static let padding: CGFloat = 10
    static let inset: CGFloat = 4
    static let fade: CGFloat = 120
    static let glow: CGFloat = 6
}

struct WaveMark: Equatable {
    enum Side {
        case voice
        case call
    }

    let side: Side
    let rect: CGRect
    let isQuiet: Bool
}

enum WaveDrawing {
    static let quietLevel = 0.06
    static let quietOpacity: Float = 0.32
    static let reducedPeriod: TimeInterval = 0.25

    static func marks(of history: WaveHistory, in size: CGSize, at time: Date, isMoving: Bool) -> [WaveMark] {
        let position = history.position(at: time)
        let isSliding = isMoving && position != nil
        let count = Int((size.width / WaveSize.step).rounded(.up)) + 3
        let still: WaveHistory.Bar? =
            if position == nil { .silent } else if isMoving { nil } else {
                history.loudest(during: reducedPeriod, before: time)
            }
        var marks: [WaveMark] = []
        marks.reserveCapacity(count * 2)
        for index in 0..<count {
            let x = size.width - WaveSize.bar - WaveSize.step * Double(isSliding ? index - 1 : index)
            guard let bar = still ?? position.flatMap({ history.bar($0.slot - index) }) else { continue }
            for (side, level) in [(WaveMark.Side.call, bar.call), (.voice, bar.voice)] {
                guard let level else { continue }
                marks.append(mark(side, level: level, x: x, height: size.height))
            }
        }
        return marks
    }

    static func offset(of history: WaveHistory, at time: Date, isMoving: Bool) -> CGFloat {
        guard isMoving, let position = history.position(at: time) else { return 0 }
        return -WaveSize.step * position.progress
    }

    private static func mark(_ side: WaveMark.Side, level: Double, x: CGFloat, height: CGFloat) -> WaveMark {
        let middle = height / 2
        let length = max(WaveSize.bar, level * (middle - WaveSize.padding))
        let y = side == .voice ? middle - WaveSize.inset - length : middle + WaveSize.inset
        return WaveMark(
            side: side, rect: CGRect(x: x, y: y, width: WaveSize.bar, height: length), isQuiet: level < quietLevel)
    }
}
