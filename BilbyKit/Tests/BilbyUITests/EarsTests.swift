import SwiftUI
import Testing

@testable import BilbyUI

struct EarsTests {
    @Test(arguments: [(EarsSize.recording, CGFloat(10)), (.compact, 5), (.inline, 3)])
    func missingSourceIsFlat(size: EarsSize, height: CGFloat) {
        #expect(EarMotion.height(level: nil, size: size) == height)
    }

    @Test(arguments: [(EarsSize.recording, 33.6), (.compact, 16.8), (.inline, 4.8)])
    func silenceRestsAtThirtyPercent(size: EarsSize, height: Double) {
        #expect(abs(EarMotion.height(level: 0, size: size) - height) < 0.001)
    }

    @Test(arguments: [(-1.0, 33.6), (0.5, 72.8), (1, 112), (3, 112)])
    func levelGoesFromRestToMaxHeight(level: Double, height: Double) {
        #expect(abs(EarMotion.height(level: level, size: .recording) - height) < 0.001)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteLevelRests(level: Double) {
        #expect(EarMotion.normalized(level) == 0)
        #expect(EarMotion.height(level: level, size: .compact) == EarMotion.height(level: 0, size: .compact))
        #expect(EarLevel(level) == .silent)
    }

    @Test(arguments: [0.0, 0.5, 1])
    func workingSourcesLeanOutward(level: Double) {
        #expect(EarMotion.tilt(level: level, side: .voice) == .degrees(-9))
        #expect(EarMotion.tilt(level: level, side: .call) == .degrees(9))
    }

    @Test func missingSourceStandsStraight() {
        #expect(EarMotion.tilt(level: nil, side: .voice) == .zero)
        #expect(EarMotion.tilt(level: nil, side: .call) == .zero)
    }

    @Test func risesFastFallsSlow() {
        #expect(EarMotion.transition(from: 20, to: 80, reduceMotion: false) == .rise)
        #expect(EarMotion.transition(from: 80, to: 20, reduceMotion: false) == .fall)
        #expect(EarTransition.rise.duration < EarTransition.fall.duration)
    }

    @MainActor
    @Test func theEarStandsAtItsLevelAndFallsFlatWithoutASource() {
        let ear = EarView(side: .voice, size: .recording)

        ear.show(0.5, reduceMotion: false)
        #expect(abs(ear.shownHeight - 72.8) < 0.001)
        ear.show(nil, reduceMotion: false)
        #expect(ear.shownHeight == 10)
    }

    @Test func reduceMotionHasNoTransition() {
        #expect(EarMotion.transition(from: 20, to: 80, reduceMotion: true) == nil)
    }

    @Test(
        arguments: [
            (nil, EarLevel.absent), (0, .silent), (-0.5, .silent), (0.2, .low), (0.5, .medium), (0.9, .high),
        ] as [(Double?, EarLevel)])
    func levelWords(level: Double?, expected: EarLevel) {
        #expect(EarLevel(level) == expected)
    }

    @Test func silenceAndMissingSourceSoundDifferent() {
        #expect(EarLevel(0).name != EarLevel(nil).name)
    }
}
