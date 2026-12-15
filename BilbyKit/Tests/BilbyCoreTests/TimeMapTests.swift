import Foundation
import Testing

@testable import BilbyCore

struct TimeMapTests {
    private let map = TimeMap(joining: [200..<500, 1_000..<1_200, 6_000..<6_100], framesPerSecond: 100)

    @Test func everyTimeMapsBackToTheCall() {
        #expect(map.uploadDuration == 6)
        #expect(map.callTimes(from: 0, to: 2.5) == 2...4.5)
        #expect(map.callTimes(from: 3.5, to: 4) == 10.5...11)
        #expect(map.callTimes(from: 5.25, to: 6) == 60.25...61)
        #expect(map.callTimes(from: 1, to: 5.5) == 3...60.5)
    }

    @Test func anEndOnABoundaryDoesNotJumpToTheNextPassage() {
        #expect(map.callTimes(from: 2, to: 3) == 4...5)
        #expect(map.callTimes(from: 3, to: 5) == 10...12)
    }

    @Test(arguments: [0.1 + 0.2 - 0.3, 0.000_2, -0.000_2])
    func aBoundaryMissedByARoundingErrorIsStillTheBoundary(error: TimeInterval) {
        let ending = map.callTimes(from: 2, to: 3 + error)
        let starting = map.callTimes(from: 3 + error, to: 4)

        #expect(abs(ending.upperBound - 5) < 0.001)
        #expect(abs(starting.lowerBound - 10) < 0.001)
    }

    @Test func aTimeOutsideTheUploadComesBackToTheNearestEdge() {
        #expect(map.callTimes(from: -1, to: 0) == 2...2)
        #expect(map.callTimes(from: 5.5, to: 30) == 60.5...61)
        #expect(map.callTimes(from: 8, to: 9) == 61...61)
    }

    @Test func anEndBeforeItsStartGivesNoBackwardsRange() {
        #expect(map.callTimes(from: 3, to: 3) == 10...10)
        #expect(map.callTimes(from: 4, to: 1) == 11...11)
    }

    @Test func anHourOfShortPassagesDoesNotDrift() {
        let passages = (0..<3_600).map { $0 * 100..<$0 * 100 + 71 }
        let long = TimeMap(joining: passages, framesPerSecond: 100)

        #expect(long.uploadDuration == 2_556)
        for (index, passage) in long.passages.enumerated() {
            #expect(passage.uploadStart == Double(index * 71) / 100)
            #expect(passage.callStart == Double(index))
        }
    }

    @Test func aMapReadBackFromJSONIsTheSame() throws {
        let data = try BilbyJSON.encoder().encode(map)

        #expect(try BilbyJSON.decoder().decode(TimeMap.self, from: data) == map)
    }

    @Test func aCutLandsInTheQuietestPlaceNearby() {
        var levels = [Float](repeating: 0.01, count: 6_100)
        levels.replaceSubrange(1_040..<1_060, with: repeatElement(0.000_1, count: 20))
        levels.replaceSubrange(700..<800, with: repeatElement(0, count: 100))

        #expect(map.cut(around: 4.5, within: 2, levels: levels, framesPerSecond: 100) == 3.55)
        #expect(map.cut(around: 5, within: 0.5, levels: levels, framesPerSecond: 100) == 5)
    }

    @Test func aPauseInsideAWordDoesNotAttractTheCut() {
        var levels = [Float](repeating: 0.01, count: 6_100)
        levels[1_080] = 0
        levels.replaceSubrange(1_020..<1_040, with: repeatElement(0.000_1, count: 20))

        #expect(map.cut(around: 4, within: 2, levels: levels, framesPerSecond: 100) == 3.35)
    }

    @Test func aCutWithTooFewLevelsStaysWhereItWasAsked() {
        #expect(map.cut(around: 4, levels: [], framesPerSecond: 100) == 4)
        #expect(map.cut(around: 9, levels: [], framesPerSecond: 100) == 6)
    }

    @Test func anEmptyMapChangesNoTime() {
        let empty = TimeMap(joining: [], framesPerSecond: 100)

        #expect(empty.uploadDuration == 0)
        #expect(empty.callTimes(from: 1, to: 2) == 1...2)
    }
}
