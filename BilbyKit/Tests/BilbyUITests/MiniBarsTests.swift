import AppKit
import Testing

@testable import BilbyUI

struct MiniBarsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test(
        arguments: [
            (0.2, 0.7, 0.7), (0.9, 0.3, 0.9), (nil, 0.4, 0.4), (0.6, nil, 0.6), (nil, nil, 0), (0, 0, 0),
        ] as [(Double?, Double?, Double)])
    func theBarsFollowTheLouderSource(voice: Double?, call: Double?, expected: Double) {
        #expect(MiniBarsShape.level(voice: voice, call: call, isVoiceMuted: false) == expected)
    }

    @Test func aMutedVoiceLeavesTheBarsToTheCall() {
        #expect(MiniBarsShape.level(voice: 0.9, call: 0.2, isVoiceMuted: true) == 0.2)
        #expect(MiniBarsShape.level(voice: 0.9, call: nil, isVoiceMuted: true) == 0)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -1])
    func aBrokenLevelCountsAsSilence(level: Double) {
        #expect(MiniBarsShape.level(voice: level, call: level, isVoiceMuted: false) == 0)
    }

    @Test func silenceRestsEveryBarAtThreePoints() {
        #expect(MiniBarsShape.heights(at: 0) == Array(repeating: 3, count: 5))
        #expect(MiniBarsShape.heights(at: .nan) == Array(repeating: 3, count: 5))
    }

    @Test func theMiddleBarReachesFourteenPoints() {
        let heights = MiniBarsShape.heights(at: 1)

        #expect(heights.count == 5)
        #expect(heights[2] == 14)
        #expect(heights.max() == heights[2])
        #expect(heights.allSatisfy { $0 > 3 && $0 <= 14 })
        #expect(MiniBarsShape.heights(at: 3) == heights)
    }

    @Test func theSameLevelGivesTheSameHeights() {
        #expect(MiniBarsShape.heights(at: 0.42) == MiniBarsShape.heights(at: 0.42))
        #expect(
            MiniBarsShape.heights(at: 0.3).indices.allSatisfy {
                MiniBarsShape.heights(at: 0.3)[$0] < MiniBarsShape.heights(at: 0.6)[$0]
            })
    }

    @Test func everyLevelShowsWithMotion() {
        var pace = MiniBarsPace()

        #expect(pace.take(0.2, at: start, reduceMotion: false) == 0.2)
        #expect(pace.take(0.8, at: start.addingTimeInterval(0.05), reduceMotion: false) == 0.8)
        #expect(pace.take(0.1, at: start.addingTimeInterval(0.1), reduceMotion: false) == 0.1)
    }

    @Test func reducedMotionShowsTheLoudestLevelFourTimesASecond() {
        var pace = MiniBarsPace()

        #expect(pace.take(0.2, at: start, reduceMotion: true) == 0.2)
        #expect(pace.take(0.9, at: start.addingTimeInterval(0.05), reduceMotion: true) == nil)
        #expect(pace.take(0.1, at: start.addingTimeInterval(0.2), reduceMotion: true) == nil)
        #expect(pace.shown == 0.2)
        #expect(pace.take(0.3, at: start.addingTimeInterval(0.25), reduceMotion: true) == 0.9)
        #expect(pace.take(0.4, at: start.addingTimeInterval(0.3), reduceMotion: true) == nil)
        #expect(pace.take(0, at: start.addingTimeInterval(0.5), reduceMotion: true) == 0.4)
    }

    @Test func reducedMotionShowsAtOnceWhenTheClockGoesBack() {
        var pace = MiniBarsPace()

        _ = pace.take(0.2, at: start, reduceMotion: true)

        #expect(pace.take(0.5, at: start.addingTimeInterval(-1), reduceMotion: true) == 0.5)
    }

    @Test func turningMotionBackOnShowsTheNextLevelAtOnce() {
        var pace = MiniBarsPace()

        _ = pace.take(0.2, at: start, reduceMotion: true)

        #expect(pace.take(0.7, at: start.addingTimeInterval(0.05), reduceMotion: false) == 0.7)
        #expect(pace.take(0.3, at: start.addingTimeInterval(0.1), reduceMotion: true) == 0.3)
    }

    @Test func reducedMotionShowsAHeldLevelByItsDueTimeWithoutAnotherLevel() {
        var pace = MiniBarsPace()

        _ = pace.take(0.9, at: start, reduceMotion: true)

        #expect(pace.take(0, at: start.addingTimeInterval(0.05), reduceMotion: true) == nil)
        #expect(pace.due == start.addingTimeInterval(0.25))
        #expect(pace.catchUp(at: start.addingTimeInterval(0.2)) == nil)
        #expect(pace.catchUp(at: start.addingTimeInterval(0.25)) == 0)
        #expect(pace.due == nil)
    }

    @Test func reducedMotionShowsAHeldPeakThenComesToRest() {
        var pace = MiniBarsPace()

        _ = pace.take(0.5, at: start, reduceMotion: true)
        _ = pace.take(0.9, at: start.addingTimeInterval(0.05), reduceMotion: true)
        _ = pace.take(0, at: start.addingTimeInterval(0.1), reduceMotion: true)

        #expect(pace.catchUp(at: start.addingTimeInterval(0.25)) == 0.9)
        #expect(pace.due == start.addingTimeInterval(0.5))
        #expect(pace.catchUp(at: start.addingTimeInterval(0.5)) == 0)
        #expect(pace.due == nil)
    }

    @Test func reducedMotionComesToRestAfterAPeakAsLoudAsTheShownLevel() {
        var pace = MiniBarsPace()

        _ = pace.take(1, at: start, reduceMotion: true)
        _ = pace.take(1, at: start.addingTimeInterval(0.05), reduceMotion: true)
        _ = pace.take(0, at: start.addingTimeInterval(0.1), reduceMotion: true)

        #expect(pace.catchUp(at: start.addingTimeInterval(0.25)) == 1)
        #expect(pace.catchUp(at: start.addingTimeInterval(0.5)) == 0)
        #expect(pace.due == nil)
    }

    @Test func nothingIsDueWhenTheShownLevelStillHolds() {
        var pace = MiniBarsPace()

        _ = pace.take(0.4, at: start, reduceMotion: true)
        _ = pace.take(0.4, at: start.addingTimeInterval(0.05), reduceMotion: true)

        #expect(pace.due == nil)
        #expect(MiniBarsPace().due == nil)
    }

    @MainActor
    @Test func theBarsComeToRestAfterAHeldSilence() {
        let view = MiniBarsView()
        let now = Date.now

        view.show(0.9, reduceMotion: true, at: now)
        view.show(0, reduceMotion: true, at: now.addingTimeInterval(0.05))
        #expect(view.shownHeights == MiniBarsShape.heights(at: 0.9))

        view.catchUp(at: now.addingTimeInterval(0.25))
        #expect(view.shownHeights == MiniBarsShape.heights(at: 0))
    }

    @MainActor
    @Test func leavingTheWindowDropsTheWait() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 40), styleMask: [], backing: .buffered, defer: true)
        let view = MiniBarsView()
        window.contentView?.addSubview(view)
        let now = Date.now

        view.show(0.9, reduceMotion: true, at: now)
        view.show(0, reduceMotion: true, at: now.addingTimeInterval(0.05))
        #expect(view.isWaiting)

        view.removeFromSuperview()
        #expect(!view.isWaiting)
    }

    @MainActor
    @Test func turningMotionBackOnDuringTheWaitShowsTheLevelAndDropsTheWait() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 40), styleMask: [], backing: .buffered, defer: true)
        let view = MiniBarsView()
        window.contentView?.addSubview(view)
        let now = Date.now

        view.show(0.9, reduceMotion: true, at: now)
        view.show(0, reduceMotion: true, at: now.addingTimeInterval(0.05))
        view.show(0, reduceMotion: false, at: now.addingTimeInterval(0.1))

        #expect(!view.isWaiting)
        #expect(view.shownHeights == MiniBarsShape.heights(at: 0))
    }

    @Test(
        arguments: [
            (nil, nil), (-1, 0), (0.5, 0.5), (3, 1), (.nan, 0), (.infinity, 0), (-.infinity, 0),
        ] as [(Double?, Double?)])
    func soundLevelsStayBetweenSilenceAndFull(level: Double?, expected: Double?) {
        #expect(SoundLevel.normalized(level) == expected)
    }
}
