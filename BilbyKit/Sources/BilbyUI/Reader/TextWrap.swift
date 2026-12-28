import Foundation

enum TextWrap {
    static let pause: TimeInterval = 0.1
    private static let budget: TimeInterval = 1 / 60

    static func waits(after lastWrap: TimeInterval) -> Bool {
        lastWrap > budget
    }
}
