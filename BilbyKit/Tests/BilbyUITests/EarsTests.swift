import SwiftUI
import Testing

@testable import BilbyUI

struct EarsTests {
    @Test func silenceIsFlat() {
        #expect(EarMotion.height(level: 0, size: .recording) == 10)
        #expect(EarMotion.height(level: 0, size: .compact) == 5)
        #expect(EarMotion.height(level: 0, size: .inline) == 3)
    }

    @Test func soundNeverLooksFlat() {
        #expect(EarMotion.height(level: 0.01, size: .recording) == 24)
        #expect(EarMotion.height(level: 0.01, size: .inline) == 5)
    }

    @Test func levelScalesToMaxHeight() {
        #expect(EarMotion.height(level: 0.5, size: .recording) == 56)
        #expect(EarMotion.height(level: 1, size: .compact) == 56)
        #expect(EarMotion.height(level: 3, size: .compact) == 56)
    }

    @Test func risesFastFallsSlow() {
        #expect(EarMotion.animation(from: 0.2, to: 0.8, reduceMotion: false) == .linear(duration: 0.06))
        #expect(EarMotion.animation(from: 0.8, to: 0.2, reduceMotion: false) == .easeOut(duration: 0.25))
    }

    @Test func reduceMotionHasNoTransition() {
        #expect(EarMotion.animation(from: 0.2, to: 0.8, reduceMotion: true) == nil)
    }

    @Test(arguments: [(0.0, EarLevel.absent), (0.2, .low), (0.5, .medium), (0.9, .high), (.nan, .absent)])
    func levelWords(level: Double, expected: EarLevel) {
        #expect(EarLevel(level) == expected)
    }
}
