import Foundation
import SwiftUI
import Testing

@testable import BilbyUI

struct WaveTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let size = CGSize(width: 600, height: WaveSize.height)

    private func time(_ slot: Double) -> Date {
        start.addingTimeInterval(slot * WaveHistory.period)
    }

    private func history(_ levels: [Double?], call: Double? = 0, capacity: Int = WaveHistory.defaultCapacity)
        -> WaveHistory
    {
        var history = WaveHistory(capacity: capacity)
        for (slot, level) in levels.enumerated() {
            history.record(voice: level, call: call, at: time(slot == 0 ? 0 : Double(slot) + 0.5))
        }
        return history
    }

    private func marks(_ history: WaveHistory, at slot: Double, isMoving: Bool = true) -> [WaveMark] {
        WaveDrawing.marks(of: history, in: size, at: time(slot), isMoving: isMoving)
    }

    private func drawnVoice(_ history: WaveHistory, at slot: Double) -> [CGFloat] {
        let offset = WaveDrawing.offset(of: history, at: time(slot), isMoving: true)
        return marks(history, at: slot).filter { $0.side == .voice }.map { $0.rect.minX + offset }
    }

    @Test func anEmptyHistoryRestsOnARowOfDots() {
        let history = WaveHistory()
        let drawn = marks(history, at: 0)

        #expect(history.isEmpty)
        #expect(history.position(at: start) == nil)
        #expect(history.bar(0) == nil)
        #expect(drawn.allSatisfy { $0.isQuiet })
        #expect(drawn.filter { $0.side == .voice }.count == drawn.filter { $0.side == .call }.count)
        #expect(drawn.first?.rect.maxX == size.width)
        #expect((drawn.last?.rect.minX ?? .infinity) < 0)
        #expect(drawn == marks(history, at: 40))
        #expect(drawn == marks(history, at: 0, isMoving: false))
        #expect(WaveDrawing.offset(of: history, at: time(40), isMoving: true) == 0)
    }

    @Test func barsBeforeTheFirstLevelAreDotsUnlessTheSourceWasMissing() {
        let history = history([0.5], call: nil)

        #expect(history.bar(-1) == WaveHistory.Bar(voice: 0, call: nil))
        #expect(history.bar(-30) == WaveHistory.Bar(voice: 0, call: nil))
    }

    @Test func theFirstLevelDoesNotEmptyTheRow() {
        let resting = marks(WaveHistory(), at: 0).filter { $0.side == .voice }.map(\.rect.minX)
        var history = WaveHistory()
        history.record(voice: 0, call: 0, at: start)
        let moving = drawnVoice(history, at: 0)

        #expect(moving.first == size.width + WaveSize.gap)
        for (dot, bar) in zip(resting, moving.dropFirst()) {
            #expect(abs(dot - bar) < 0.001)
        }
    }

    @Test func aForgottenBarIsNotASilence() {
        let history = history([0.1, 0.2, 0.3, 0.4, 0.5, 0.6], capacity: 4)

        #expect(history.bar(-1) == nil)
        #expect(history.bar(0) == nil)
    }

    @Test func barsKeepTheOrderOfTime() {
        let history = history([0.1, 0.2, 0.3])

        #expect(history.bar(0)?.voice == 0.1)
        #expect(history.bar(1)?.voice == 0.2)
        #expect(history.bar(2)?.voice == 0.3)
        #expect(history.bar(-1) == WaveHistory.Bar(voice: 0, call: 0))
    }

    @Test func aBarKeepsTheLoudestLevelItReceived() {
        var history = WaveHistory()
        history.record(voice: 0.2, call: 0.6, at: time(0))
        history.record(voice: 0.9, call: 0.1, at: time(0.5))
        history.record(voice: 0.1, call: 0, at: time(0.9))

        #expect(history.bar(0) == WaveHistory.Bar(voice: 0.9, call: 0.6))
        #expect(history.latest == WaveHistory.Bar(voice: 0.1, call: 0))
    }

    @Test func theCapacityForgetsTheOldestBars() {
        let history = history([0.1, 0.2, 0.3, 0.4, 0.5, 0.6], capacity: 4)

        #expect(history.bar(1) == nil)
        #expect(history.bar(2)?.voice == 0.3)
        #expect(history.bar(5)?.voice == 0.6)
    }

    @Test func aMissingSourceIsNotASilence() {
        let history = history([nil, 0, nil])

        #expect(history.bar(0)?.voice == nil)
        #expect(history.bar(1)?.voice == 0)
        #expect(history.bar(2)?.voice == nil)
        #expect(history.bar(2)?.call == 0)
    }

    @Test func aSoundInTheSlotWinsOverAMissingSource() {
        var history = WaveHistory()
        history.record(voice: 0.5, call: 0, at: time(0))
        history.record(voice: nil, call: 0, at: time(0.5))

        #expect(history.bar(0)?.voice == 0.5)
        #expect(history.latest.voice == nil)
    }

    @Test func slotsWithoutLevelsRestOrStayMissing() {
        var history = WaveHistory()
        history.record(voice: nil, call: 0.8, at: time(0))
        history.record(voice: nil, call: 0.8, at: time(3.5))

        #expect(history.bar(1) == WaveHistory.Bar(voice: nil, call: 0))
        #expect(history.bar(2) == WaveHistory.Bar(voice: nil, call: 0))
        #expect(history.bar(4) == WaveHistory.Bar(voice: nil, call: 0))
    }

    @Test(arguments: [(3.0, 1.0), (-1, 0), (.nan, 0), (.infinity, 0), (-.infinity, 0)])
    func outOfRangeLevelsAreClamped(level: Double, kept: Double) {
        var history = WaveHistory()
        history.record(voice: level, call: level, at: start)

        #expect(history.bar(0) == WaveHistory.Bar(voice: kept, call: kept))
    }

    @Test func aLateOrRepeatedLevelNeitherJumpsNorSpeedsUp() {
        let steady = history([0.4, 0.4, 0.4, 0.4])
        var shaken = steady
        shaken.record(voice: 0.4, call: 0, at: time(3.2))
        shaken.record(voice: 0.4, call: 0, at: time(3.2))
        shaken.record(voice: 0.4, call: 0, at: time(1.5))

        for slot in [3.3, 3.6, 3.99] {
            #expect(shaken.position(at: time(slot)) == steady.position(at: time(slot)))
            #expect(marks(shaken, at: slot) == marks(steady, at: slot))
            #expect(drawnVoice(shaken, at: slot) == drawnVoice(steady, at: slot))
        }
        #expect(shaken.bar(1) == steady.bar(1))
    }

    @Test func theWaveSlidesOneBarPerPeriod() {
        let history = history(Array(repeating: 0.5, count: 100))
        let before = drawnVoice(history, at: 99.25)
        let after = drawnVoice(history, at: 99.75)

        #expect(before.count == after.count)
        for (old, new) in zip(before, after) {
            #expect(abs(old - new - WaveSize.step / 2) < 0.001)
        }
    }

    @Test func theWaveDoesNotJumpAtTheTurnOfABar() {
        let history = history(Array(repeating: 0.5, count: 100))
        let end = drawnVoice(history, at: 98.9999)
        let next = drawnVoice(history, at: 99.0001)

        for (old, new) in zip(end, next.dropFirst()) {
            #expect(abs(old - new) < 0.01)
        }
    }

    @Test func theNewestBarEntersFromTheRight() throws {
        let history = history([0.9])
        let entering = try #require(drawnVoice(history, at: 0.5).first)
        let entered = try #require(drawnVoice(history, at: 0.99).first)

        #expect(abs(entering - (size.width - WaveSize.bar + WaveSize.step / 2)) < 0.001)
        #expect(entered + WaveSize.bar < size.width + WaveSize.step * 0.02)
        #expect(entered + WaveSize.bar > size.width - 0.001)
    }

    @Test func yourVoiceRisesAndTheCallFalls() throws {
        let history = history([0.8, 0.8], call: 0.8)
        let drawn = marks(history, at: 1.99)
        let voice = try #require(drawn.filter { $0.side == .voice }.dropFirst().first)
        let call = try #require(drawn.filter { $0.side == .call }.dropFirst().first)

        #expect(voice.rect.maxY <= size.height / 2)
        #expect(call.rect.minY >= size.height / 2)
        #expect(abs(voice.rect.height - 0.8 * (size.height / 2 - WaveSize.padding)) < 0.01)
    }

    @Test func silenceIsAFaintDot() throws {
        let history = history([0, 0])
        let dot = try #require(marks(history, at: 1.99).first { $0.side == .voice })

        #expect(dot.isQuiet)
        #expect(dot.rect.height == WaveSize.bar)
    }

    @Test func aMissingSideIsEmpty() {
        let drawn = marks(history([nil, nil, nil]), at: 2.99)

        #expect(!drawn.contains { $0.side == .voice })
        #expect(drawn.contains { $0.side == .call })
    }

    @Test(arguments: [420.0, 3_000])
    func theWaveFillsAnyWidth(width: Double) {
        let history = history(Array(repeating: 0.5, count: WaveHistory.defaultCapacity))
        let drawn = WaveDrawing.marks(
            of: history, in: CGSize(width: width, height: WaveSize.height),
            at: time(Double(WaveHistory.defaultCapacity) - 0.5), isMoving: true
        )
        .filter { $0.side == .voice }

        #expect((drawn.last?.rect.minX ?? .infinity) < -WaveSize.step)
    }

    @Test func aStoppedWaveStandsStill() {
        var history = history([0.5, 0.7, 0.3])
        history.stop(at: time(2.6))
        history.record(voice: 1, call: 1, at: time(3.5))

        #expect(history.isStopped)
        #expect(history.latest.voice == 0.3)
        #expect(marks(history, at: 2.6) == marks(history, at: 40))
        #expect(drawnVoice(history, at: 2.6) == drawnVoice(history, at: 40))
    }

    @Test func reducedMotionHoldsTheLoudestLevelOfTheLastQuarterSecond() {
        var history = history([0.2, 0.2, 0.2, 0.2], call: 0.1)
        history.record(voice: 0.9, call: 0.1, at: time(4.1))
        history.record(voice: 0.2, call: 0.1, at: time(5.1))
        let drawn = marks(history, at: 5.5, isMoving: false)
        let voice = drawn.filter { $0.side == .voice }
        let call = drawn.filter { $0.side == .call }

        #expect(Set(voice.map(\.rect.height)).count == 1)
        #expect(abs((voice.first?.rect.height ?? 0) - 0.9 * (size.height / 2 - WaveSize.padding)) < 0.01)
        #expect(Set(call.map(\.rect.height)).count == 1)
    }

    @Test func reducedMotionDoesNotScroll() {
        let history = history(Array(repeating: 0.5, count: 20))

        #expect(marks(history, at: 19.2, isMoving: false) == marks(history, at: 19.9, isMoving: false))
        #expect(marks(history, at: 19.2, isMoving: false).first?.rect.maxX == size.width)
    }

    @Test func reducedMotionIgnoresTheSlotStillFilling() {
        var history = history(Array(repeating: 0.2, count: 6))
        let before = marks(history, at: 5.5, isMoving: false)
        history.record(voice: 1, call: 1, at: time(5.6))

        #expect(marks(history, at: 5.5, isMoving: false) == before)
    }

    @Test(
        arguments: [
            (nil, SoundLevel.absent), (0, .silent), (-0.5, .silent), (0.2, .low), (0.5, .medium), (0.9, .high),
            (.nan, .silent),
        ] as [(Double?, SoundLevel)])
    func levelWords(level: Double?, expected: SoundLevel) {
        #expect(SoundLevel(level) == expected)
    }

    @Test func silenceAndMissingSourceSoundDifferent() {
        #expect(SoundLevel(0).name != SoundLevel(nil).name)
    }

    @Test func voiceOverSaysMutedAndMacAudio() {
        let muted = SoundLevel.spoken(voice: nil, call: 0, isInCall: true, isVoiceMuted: true)
        let missing = SoundLevel.spoken(voice: nil, call: 0, isInCall: true, isVoiceMuted: false)
        let alone = SoundLevel.spoken(voice: nil, call: 0, isInCall: false, isVoiceMuted: false)

        #expect(muted != missing)
        #expect(alone != missing)
    }
}
