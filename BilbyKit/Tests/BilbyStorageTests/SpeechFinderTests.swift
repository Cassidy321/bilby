import BilbyCore
import Foundation
import Testing

@testable import BilbyStorage

struct SpeechFinderTests {
    private let voice: Float = -46
    private let noise: Float = -90

    private func track(_ parts: (decibels: Float, seconds: Double)...) -> [Float] {
        parts.flatMap { part in
            [Float](repeating: pow(10, part.decibels / 10), count: Int((part.seconds * 100).rounded()))
        }
    }

    private func passages(in levels: [Float], beforeEchoRemoval original: [Float]? = nil) -> [ClosedRange<Double>] {
        let map = SpeechFinder.speech(in: levels, beforeEchoRemoval: original)?.map
        return (map?.passages ?? []).map { $0.callStart...$0.callStart + $0.duration }
    }

    @Test func aShortPauseStaysInThePassage() {
        #expect(passages(in: track((noise, 2), (voice, 1), (noise, 1), (voice, 1), (noise, 2))) == [1.5...5.5])
    }

    @Test func aLongSilenceLeavesOneSecond() throws {
        let levels = track((noise, 2), (voice, 1), (noise, 20), (voice, 1), (noise, 2))
        let speech = try #require(SpeechFinder.speech(in: levels))

        #expect(passages(in: levels) == [1.5...3.5, 22.5...24.5])
        #expect(speech.map.uploadDuration == 4)
        #expect(speech.map.callTimes(from: 0.5, to: 1.5) == 2...3)
        #expect(speech.map.callTimes(from: 2.5, to: 3.5) == 23...24)
    }

    @Test func speechAtBothEndsIsKeptWhole() {
        #expect(passages(in: track((voice, 1), (noise, 10), (voice, 1.01))) == [0...1.5, 10.5...12.01])
    }

    @Test func aTrackFullOfSpeechIsOnePassage() {
        #expect(passages(in: track((voice, 60))) == [0...60])
    }

    @Test func aClickIsNotSpeech() {
        #expect(passages(in: track((noise, 5), (-20, 0.06), (noise, 5), (voice, 2), (noise, 5))) == [9.56...12.56])
        #expect(SpeechFinder.speech(in: track((noise, 5), (-20, 0.06), (noise, 5))) == nil)
    }

    @Test func echoThatWasTurnedDownIsNotSpeech() {
        let cleaned = track((noise, 2), (voice, 2), (noise, 3), (-55, 3), (noise, 2))
        let original = track((noise, 2), (voice, 2), (noise, 3), (-30, 3), (noise, 2))

        #expect(passages(in: cleaned, beforeEchoRemoval: original) == [1.5...4.5])
        #expect(passages(in: cleaned) == [1.5...4.5, 6.5...10.5])
    }

    @Test(arguments: [(5.9, true), (6.1, false)])
    func echoRemovalMayLowerAVoiceBySixDecibels(reduction: Float, isKept: Bool) {
        let cleaned = track((noise, 2), (voice, 2), (noise, 2))
        let original = track((noise, 2), (voice + reduction, 2), (noise, 2))

        #expect(passages(in: cleaned, beforeEchoRemoval: original) == (isKept ? [1.5...4.5] : []))
    }

    @Test func aMicrophoneHoldingOnlyEchoIsNotSent() {
        let cleaned = track((noise, 2), (-55, 10), (noise, 2))
        let original = track((noise, 2), (-30, 10), (noise, 2))

        #expect(SpeechFinder.speech(in: cleaned, beforeEchoRemoval: original) == nil)
    }

    @Test func framesWithoutAnOriginalLevelAreStillHeard() {
        let cleaned = track((voice, 1), (noise, 3), (voice, 1))

        #expect(passages(in: cleaned, beforeEchoRemoval: track((voice, 1))) == [0...1.5, 3.5...5])
    }

    @Test func aQuietVoiceIsKept() {
        let levels = track((noise, 2), (-20, 2), (noise, 3), (-52, 2), (noise, 2))

        #expect(passages(in: levels) == [1.5...4.5, 6.5...9.5])
    }

    @Test func aLoudSoundDoesNotEraseAQuietVoice() {
        #expect(passages(in: track((-10, 6), (noise, 5), (voice, 100))) == [0...6.5, 10.5...111])
    }

    @Test func shortAnswersAreCutOutAtTheirOwnLevel() throws {
        let answers = (0..<60).flatMap { _ in track((noise, 30), (voice, 0.3), (noise, 29.7)) }
        let speech = try #require(SpeechFinder.speech(in: answers))

        #expect(speech.map.passages.count == 60)
        #expect(abs(speech.map.uploadDuration - 78) < 0.01)
        #expect(abs(speech.level - voice) < 0.1)
    }

    @Test(arguments: [(0.08, false), (0.1, true)])
    func speechLastsATenthOfASecond(seconds: Double, isKept: Bool) {
        let levels = track((noise, 2), (voice, 2), (noise, 5), (voice, seconds), (noise, 5))

        #expect(passages(in: levels).count == (isKept ? 2 : 1))
    }

    @Test func someoneWhoBarelySpeaksInAnHourIsHeard() throws {
        let levels = track((-76, 1_800), (voice, 20), (-76, 1_780))
        let speech = try #require(SpeechFinder.speech(in: levels))
        let word = speech.map.passages.contains {
            $0.callStart <= 1_800 && $0.callStart + $0.duration >= 1_820
        }

        #expect(word)
        #expect(abs(speech.level - voice) < 2)
    }

    @Test func aSingleWordInASilentHourIsHeard() {
        let levels = track((-160, 1_800), (voice, 0.2), (-160, 1_799.8))

        #expect(passages(in: levels).contains { $0.contains(1_800) && $0.contains(1_800.2) })
    }

    @Test func digitalSilenceGivesNoPassage() {
        #expect(SpeechFinder.speech(in: [Float](repeating: 0, count: 6_000)) == nil)
        #expect(SpeechFinder.speech(in: []) == nil)
    }

    @Test func backgroundNoiseAloneGivesNoPassage() {
        #expect(SpeechFinder.speech(in: track((-72, 30), (-65, 30))) == nil)
    }

    @Test func theSpeechLevelIsTheMeanEnergyOfTheVoiceWithoutItsSilences() throws {
        let voice = (0..<500).flatMap { _ in track((-40, 0.01), (-60, 0.01), (-45, 0.02)) }
        let speech = try #require(SpeechFinder.speech(in: track((noise, 10)) + voice + track((noise, 10))))

        #expect(abs(speech.level - -43.87) < 0.01)
    }
}
