import SwiftUI

enum EarMotion {
    static func height(level: Double, size: EarsSize) -> CGFloat {
        guard level > 0 else { return size.flatHeight }
        return max(size.width, size.maxHeight * min(level, 1))
    }

    static func animation(from old: Double, to new: Double, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return new > old ? .linear(duration: 0.06) : .easeOut(duration: 0.25)
    }
}
