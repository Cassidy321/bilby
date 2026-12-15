import Accelerate
import Foundation
import Testing
import os

@testable import BilbyStorage

@Suite(.serialized, .timeLimit(.minutes(5)))
struct EchoTests {
    private static let rate = EchoRemover.sampleRate

    private struct Cleaned {
        let samples: [Float]
        let levels: EchoLevels
    }

    private func clean(
        _ microphone: [Float], against call: [Float], blockSize: Int = EchoRemover.blockSize
    ) async throws -> Cleaned {
        let written = OSAllocatedUnfairLock(initialState: [Float]())
        let levels = try await AudioWork().removeEcho(
            count: microphone.count, blockSize: blockSize,
            microphone: { Array(microphone[$0]) },
            call: { Array(call[$0]) },
            write: { samples in written.withLock { $0 += samples } })
        return Cleaned(samples: written.withLock { $0 }, levels: levels)
    }

    private func reduction(_ cleaned: [Float], from original: [Float]) -> Float {
        10 * log10f(vDSP.meanSquare(original) / max(vDSP.meanSquare(cleaned), 1e-20))
    }

    @Test func theCallIsRemovedFromTheMicrophone() async throws {
        let call = Sound.speech(seconds: 40, seed: 1)
        let microphone = Sound.mix(Sound.echo(of: call), Sound.roomNoise(seconds: 40))

        let cleaned = try await clean(microphone, against: call)

        #expect(cleaned.samples.count == microphone.count)
        #expect(reduction(cleaned.samples, from: microphone) > 15)
        let before = vDSP.mean(cleaned.levels.before)
        let after = vDSP.mean(cleaned.levels.after)
        #expect(cleaned.levels.before.count == 4_000)
        #expect(abs(before / vDSP.meanSquare(microphone) - 1) < 0.001)
        #expect(abs(after / vDSP.meanSquare(cleaned.samples) - 1) < 0.001)
    }

    @Test func theVoiceAloneIsLeftUntouched() async throws {
        let call = Sound.speech(seconds: 40, seed: 1, spoken: 0..<20)
        let voice = Sound.speech(seconds: 40, seed: 2, spoken: 21..<40)
        let microphone = Sound.mix(Sound.echo(of: call), voice, Sound.roomNoise(seconds: 40))

        let cleaned = try await clean(microphone, against: call)

        let alone = 21 * Self.rate..<40 * Self.rate
        let change = vDSP.subtract(cleaned.samples[alone], microphone[alone])
        #expect(reduction(change, from: Array(microphone[alone])) > 40)
    }

    @Test func withoutEchoTheMicrophoneComesBackSampleForSample() async throws {
        let call = Sound.speech(seconds: 40, seed: 1)
        let microphone = Sound.mix(Sound.speech(seconds: 40, seed: 2), Sound.roomNoise(seconds: 40))

        let cleaned = try await clean(microphone, against: call)

        #expect(cleaned.samples == microphone)
        #expect(cleaned.levels.before == cleaned.levels.after)
    }

    @Test func puttingAHeadsetOnHalfwayKeepsTheRestOfTheVoice() async throws {
        let call = Sound.speech(seconds: 60, seed: 1)
        var echo = Sound.echo(of: call)
        echo.replaceSubrange(30 * Self.rate..<echo.count, with: repeatElement(0, count: 30 * Self.rate))
        let microphone = Sound.mix(
            echo, Sound.speech(seconds: 60, seed: 2, spoken: 30..<60), Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        let faded = 30 * Self.rate + Self.rate / 50
        #expect(
            reduction(Array(cleaned.samples[..<(30 * Self.rate)]), from: Array(microphone[..<(30 * Self.rate)])) > 15)
        #expect(cleaned.samples[faded...] == microphone[faded...])
    }

    @Test(arguments: [0, 30]) func theFirstWordsAreRemovedToo(echoStart: Int) async throws {
        let call = Sound.speech(seconds: 60, seed: 1)
        var echo = Sound.echo(of: call)
        echo.replaceSubrange(0..<echoStart * Self.rate, with: repeatElement(0, count: echoStart * Self.rate))
        let microphone = Sound.mix(echo, Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        let firstWords = echoStart * Self.rate + Self.rate / 50..<echoStart * Self.rate + Self.rate / 2
        #expect(reduction(Array(cleaned.samples[firstWords]), from: Array(microphone[firstWords])) > 12)
    }

    @Test func anEchoLongerThanTheFilterIsRemovedToo() async throws {
        let call = Sound.speech(seconds: 40, seed: 1)
        let microphone = Sound.mix(Sound.echo(of: call, room: 0.3), Sound.roomNoise(seconds: 40))

        let cleaned = try await clean(microphone, against: call)

        #expect(reduction(cleaned.samples, from: microphone) > 15)
    }

    @Test func aBriefReplyLosesItsEchoToo() async throws {
        let reply = 41 * Self.rate..<41 * Self.rate + Self.rate / 2
        let call = Sound.speech(seconds: 60, seed: 1).enumerated().map { index, sample in
            index < 30 * Self.rate || reply.contains(index) ? sample : 0
        }
        let microphone = Sound.mix(Sound.echo(of: call, room: 0.3), Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        #expect(reduction(Array(cleaned.samples[reply]), from: Array(microphone[reply])) > 13)
    }

    @Test func aRoomThatChangesIsFollowed() async throws {
        let call = Sound.speech(seconds: 60, seed: 1)
        let larger = 30 * Self.rate..<60 * Self.rate
        var echo = Sound.echo(of: call)
        echo.replaceSubrange(larger, with: Sound.echo(of: call, room: 0.4)[larger])
        let microphone = Sound.mix(echo, Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        #expect(reduction(Array(cleaned.samples[larger]), from: Array(microphone[larger])) > 11)
    }

    @Test func theSwitchBetweenTwoSlicesIsGradual() {
        let original = [Float](repeating: 1, count: 1_000)
        let cleaned = [Float](repeating: 0, count: 1_000)

        let mixed = EchoRemover.crossfade(original, cleaned, from: false, to: true, at: 256)

        #expect(mixed[..<256] == original[..<256])
        #expect(mixed[(256 + EchoRemover.fadeLength)...].allSatisfy { $0 == 0 })
        #expect(zip(mixed, mixed.dropFirst()).allSatisfy { $0 - $1 < 0.004 })
    }

    @Test(arguments: [50e-6, -50e-6]) func aSpeakerOnAnotherClockIsStillCancelled(drift: Double) async throws {
        let call = Sound.speech(seconds: 60, seed: 1)
        let microphone = Sound.mix(Sound.echo(of: call, drift: drift), Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        #expect(reduction(cleaned.samples, from: microphone) > 15)
    }

    @Test(arguments: [50e-6, -50e-6]) func theCallStaysInStepAfterAnHourOnAnotherClock(drift: Double) throws {
        let count = 3_600 * Self.rate
        let windows = stride(from: 0, to: Double(count), by: Double(10 * Self.rate)).map { center in
            EchoWindow(center: center, lag: 1_280 + drift * center, isSharp: true)
        }
        let late = count - Self.rate
        func tone(_ position: Double) -> Float { Float(sin(position / 20)) }
        let call = SampleWindow(count: count, blockSize: 10 * Self.rate) { block in
            guard block.upperBound == count else { return [Float](repeating: 0, count: block.count) }
            return block.map { tone(Double($0)) }
        }

        var reference = EchoReference(call: call, alignment: try #require(EchoAlignment(windows)))
        let heard = try reference.samples(for: late..<late + 100)

        for index in 0..<100 {
            let played = (Double(late + index + EchoReference.lead) - 1_280) / (1 + drift)
            #expect(abs(heard[index + EchoCanceller.taps - 1] - tone(played)) < 0.02)
        }
    }

    @Test func aDelayBelowZeroIsMeasured() throws {
        let call = Sound.speech(seconds: 10, seed: 1)
        let microphone = Sound.mix(Sound.echo(of: call, delay: -0.05), Sound.roomNoise(seconds: 10))

        let windows = try EchoAligner().windows(
            microphone: SampleWindow(count: call.count, blockSize: call.count) { _ in microphone },
            call: SampleWindow(count: call.count, blockSize: call.count) { _ in call })

        #expect(!windows.isEmpty)
        #expect(windows.allSatisfy { $0.isSharp && abs($0.lag + 800) < 1 })
    }

    @Test func anEchoThatDriftsAheadOfTheCallIsFollowed() throws {
        let windows = (0..<3_000).map { second in
            EchoWindow(center: Double(second * Self.rate), lag: 1_000 - 0.8 * Double(second), isSharp: true)
        }

        let slices = try #require(EchoAlignment(windows)).slices(of: 3_000 * Self.rate)

        #expect(slices.allSatisfy { $0.isCleaned })
    }

    @Test func theVoiceHeardBackInTheCallIsKept() async throws {
        let voice = Sound.speech(seconds: 40, seed: 2)
        let microphone = Sound.mix(voice, Sound.roomNoise(seconds: 40))
        let late = [Float](repeating: 0, count: Self.rate / 10) + voice.dropLast(Self.rate / 10)

        let cleaned = try await clean(microphone, against: vDSP.multiply(0.3, late))

        #expect(cleaned.samples == microphone)
    }

    @Test func theNoiseOfAQuietCallDoesNotCoverTheVoice() async throws {
        let background = vDSP.multiply(10, Sound.roomNoise(seconds: 60, seed: 98))
        let call = Sound.mix(Sound.speech(seconds: 60, seed: 1, spoken: 0..<30), background)
        let voice = Sound.speech(seconds: 60, seed: 2, spoken: 30..<60)
        let microphone = Sound.mix(Sound.echo(of: call), voice, Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        let alone = 31 * Self.rate..<60 * Self.rate
        let change = vDSP.subtract(cleaned.samples[alone], microphone[alone])
        #expect(reduction(change, from: Array(microphone[alone])) > 20)
    }

    @Test func theOtherPersonComingBackIsNotLouderThanRecorded() async throws {
        let pause = 10 * Self.rate..<20 * Self.rate
        var call = Sound.speech(seconds: 30, seed: 1)
        call.replaceSubrange(pause, with: repeatElement(0, count: pause.count))
        let microphone = Sound.mix(
            Sound.echo(of: call), Sound.speech(seconds: 30, seed: 2, spoken: 10..<19), Sound.roomNoise(seconds: 30))

        let cleaned = try await clean(microphone, against: call)

        let back = 20 * Self.rate..<21 * Self.rate
        #expect(reduction(Array(cleaned.samples[back]), from: Array(microphone[back])) > 10)
    }

    @Test func theVoiceIsKeptOnceTheHeadsetIsOnInTheMiddleOfASlice() async throws {
        let call = Sound.speech(seconds: 60, seed: 1)
        var echo = Sound.echo(of: call)
        echo.replaceSubrange(40 * Self.rate..<echo.count, with: repeatElement(0, count: 20 * Self.rate))
        let voice = Sound.speech(seconds: 60, seed: 2, spoken: 41..<60)
        let microphone = Sound.mix(echo, voice, Sound.roomNoise(seconds: 60))

        let cleaned = try await clean(microphone, against: call)

        let alone = 41 * Self.rate..<60 * Self.rate
        let change = vDSP.subtract(cleaned.samples[alone], microphone[alone])
        #expect(reduction(change, from: Array(microphone[alone])) > 8)
    }

    @Test func theBlockSizeDoesNotChangeTheResult() async throws {
        let call = Sound.speech(seconds: 45, seed: 1)
        let microphone = Sound.mix(
            Sound.echo(of: call, drift: 50e-6), Sound.speech(seconds: 45, seed: 2, spoken: 10..<40),
            Sound.roomNoise(seconds: 45))

        let whole = try await clean(microphone, against: call, blockSize: microphone.count)

        #expect(whole.samples != microphone)
        for blockSize in [7_777, 30 * Self.rate] {
            let cleaned = try await clean(microphone, against: call, blockSize: blockSize)
            #expect(cleaned.samples == whole.samples)
            #expect(cleaned.levels == whole.levels)
        }
    }

    @Test func eachTrackIsReadInOrderFromItsStart() async throws {
        let call = Sound.speech(seconds: 45, seed: 1)
        let microphone = Sound.echo(of: call)
        let blocks = OSAllocatedUnfairLock(initialState: [[Range<Int>]](repeating: [], count: 2))

        _ = try await AudioWork().removeEcho(
            count: call.count,
            microphone: { block in
                blocks.withLock { $0[0].append(block) }
                return Array(microphone[block])
            },
            call: { block in
                blocks.withLock { $0[1].append(block) }
                return Array(call[block])
            },
            write: { _ in })

        for track in blocks.withLock({ $0 }) {
            #expect(track.count { $0.lowerBound == 0 } == 2)
            for (block, next) in zip(track, track.dropFirst()) {
                #expect(next.lowerBound == block.upperBound || next.lowerBound == 0)
            }
        }
    }

    @Test func aBlockShorterThanAskedIsRefused() async throws {
        let call = Sound.speech(seconds: 20, seed: 1)

        await #expect(throws: EchoError.incompleteBlock) {
            _ = try await AudioWork().removeEcho(
                count: call.count, microphone: { Array(call[$0].dropLast()) }, call: { Array(call[$0]) },
                write: { _ in })
        }
    }

    @Test func aSilentCallChangesNothing() async throws {
        let microphone = Sound.mix(Sound.speech(seconds: 20, seed: 2), Sound.roomNoise(seconds: 20))

        let cleaned = try await clean(microphone, against: [Float](repeating: 0, count: microphone.count))

        #expect(cleaned.samples == microphone)
    }

    @Test(arguments: [3, 6]) func cancellingStopsWithinABlock(lastBlock: Int) async throws {
        let call = Sound.speech(seconds: 35, seed: 1)
        let microphone = Sound.echo(of: call)
        let blocks = OSAllocatedUnfairLock(initialState: 0)
        let read: @Sendable (Range<Int>) -> [Float] = { range in
            let count = blocks.withLock { count in
                count += 1
                return count
            }
            if count == lastBlock { withUnsafeCurrentTask { $0?.cancel() } }
            return Array(call[range])
        }

        await #expect(throws: CancellationError.self) {
            _ = try await AudioWork().removeEcho(
                count: call.count, microphone: { Array(microphone[$0]) }, call: read, write: { _ in })
        }

        #expect(blocks.withLock { $0 } == lastBlock)
    }

    @Test func anEchoHeardOnlyAtTheStartOfALongCallIsFound() throws {
        var random = Sound.Random(seed: 3)
        let windows = (0..<3_000).map { second in
            let isEcho = second < 25
            return EchoWindow(
                center: Double(second * Self.rate), lag: isEcho ? 1_280 : random.next(in: 0..<6_400),
                isSharp: isEcho || second % 50 == 0)
        }

        let alignment = try #require(EchoAlignment(windows))

        #expect(abs(alignment.lag - 1_280) < 1)
        let slices = alignment.slices(of: 3_000 * Self.rate)
        #expect(slices.count == 100)
        #expect(slices.filter(\.isCleaned).map(\.range) == [0..<30 * Self.rate])
    }

    @Test func aSliceWithoutEnoughEvidenceFollowsTheOthers() throws {
        enum Evidence {
            case echo
            case chance
            case otherSounds
            case silence
        }
        let evidence: [Evidence] = [.silence, .echo, .silence, .chance, .otherSounds, .silence, .chance, .echo]
        let windows = evidence.enumerated().flatMap { slice, evidence in
            (evidence == .silence ? 0..<0 : 0..<8).map { second in
                EchoWindow(
                    center: Double((slice * 30 + second) * Self.rate), lag: evidence == .otherSounds ? 5_000 : 1_280,
                    isSharp: evidence != .chance || second < 2)
            }
        }

        let slices = try #require(EchoAlignment(windows)).slices(of: evidence.count * 30 * Self.rate)

        #expect(slices.map(\.isCleaned) == [true, true, true, true, false, false, false, true])
        #expect(slices.map(\.warmsUp) == [false, true, false, false, false, false, false, true])
    }
}

private enum Sound {
    struct Random: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }

        mutating func next(in range: Range<Double>) -> Double {
            Double.random(in: range, using: &self)
        }

        mutating func noise() -> Float {
            Float.random(in: -1...1, using: &self)
        }
    }

    private static let rate = EchoRemover.sampleRate

    static func speech(seconds: Int, seed: UInt64, spoken: Range<Int>? = nil) -> [Float] {
        var random = Random(seed: seed)
        let spoken = spoken ?? 0..<seconds
        var smoothed: Float = 0
        var syllable: Float = 0
        return (0..<seconds * rate).map { index in
            if index % (rate / 5) == 0 { syllable = abs(random.noise()) }
            smoothed = 0.7 * smoothed + 0.3 * random.noise()
            let opening = sinf(.pi * Float(index % (rate / 5)) / Float(rate / 5))
            return spoken.contains(index / rate) ? 0.5 * syllable * opening * smoothed : 0
        }
    }

    static func roomNoise(seconds: Int, seed: UInt64 = 99) -> [Float] {
        var random = Random(seed: seed)
        return (0..<seconds * rate).map { _ in 0.0002 * random.noise() }
    }

    static func echo(of call: [Float], delay: Double = 0.08, drift: Double = 0, room length: Double = 0.06) -> [Float] {
        var random = Random(seed: 7)
        let taps = Int(length * Double(rate))
        let room = [0.3] + (1..<taps).map { 0.1 * random.noise() * expf(-5 * Float($0) / Float(taps)) }
        let shift = Int(delay * Double(rate))
        let played = call.indices.map { index -> Float in
            let position = Double(index - shift) * (1 - drift)
            let base = Int(position.rounded(.down))
            guard base >= 0, base + 1 < call.count else { return 0 }
            let fraction = Float(position - Double(base))
            return call[base] * (1 - fraction) + call[base + 1] * fraction
        }
        let padded = [Float](repeating: 0, count: taps - 1) + played + [0]
        return vDSP.convolve(padded, withKernel: room)
    }

    static func mix(_ sounds: [Float]...) -> [Float] {
        sounds.dropFirst().reduce(sounds[0]) { vDSP.add($0, $1) }
    }
}
