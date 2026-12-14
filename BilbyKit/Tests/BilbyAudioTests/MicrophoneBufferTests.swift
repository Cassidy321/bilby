import AVFoundation
import BilbyCore
import Testing

@testable import BilbyAudio

struct MicrophoneBufferTests {
    private let reading = HostTimeReading(absolute: 900, continuous: 1_400)

    private func pcm(_ channels: [[Float]], interleaved: Bool) throws -> AVAudioPCMBuffer {
        let format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: AVAudioChannelCount(channels.count),
                interleaved: interleaved))
        let frames = channels[0].count
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try #require(buffer.floatChannelData)
        for (channel, samples) in channels.enumerated() {
            for (frame, sample) in samples.enumerated() {
                if interleaved {
                    data[0][frame * channels.count + channel] = sample
                } else {
                    data[channel][frame] = sample
                }
            }
        }
        return buffer
    }

    @Test func aMonoInputIsCopiedAsItIs() throws {
        let buffer = try #require(
            MicrophoneBuffer(
                try pcm([[0.1, 0.2, -0.3]], interleaved: false), at: AVAudioTime(hostTime: 500), readAt: reading))

        #expect(buffer.samples == [0.1, 0.2, -0.3])
        #expect(buffer.sampleRate == 16_000)
        #expect(buffer.hostTime == 500)
        #expect(buffer.capturedAt == reading)
    }

    @Test func separateChannelsAreMixedIntoOne() throws {
        let buffer = try #require(
            MicrophoneBuffer(
                try pcm([[0.5, 0.25, 1], [0.25, -0.75, 0]], interleaved: false), at: AVAudioTime(hostTime: 500),
                readAt: reading))

        #expect(buffer.samples == [0.375, -0.25, 0.5])
    }

    @Test func interleavedChannelsAreMixedIntoOne() throws {
        let buffer = try #require(
            MicrophoneBuffer(
                try pcm([[0.5, 1], [0, 0.5]], interleaved: true), at: AVAudioTime(hostTime: 500), readAt: reading))

        #expect(buffer.samples == [0.25, 0.75])
    }

    @Test func withoutAHostTimeTheBufferIsPlacedAtTheStartOfItsCapture() throws {
        let readAt = HostTimeReading(absolute: 10_000_000_000, continuous: 10_000_000_000)
        let samples = [Float](repeating: 0.1, count: 1_600)
        let buffer = try #require(
            MicrophoneBuffer(
                try pcm([samples], interleaved: false), at: AVAudioTime(sampleTime: 0, atRate: 16_000), readAt: readAt))

        let captured = AVAudioTime.seconds(forHostTime: readAt.absolute - buffer.hostTime)
        #expect(abs(captured - 0.1) < 0.000_001)
    }

    @Test func anEmptyBufferIsNothing() throws {
        let buffer = try pcm([[0.1]], interleaved: false)
        buffer.frameLength = 0

        #expect(MicrophoneBuffer(buffer, at: AVAudioTime(hostTime: 500), readAt: reading) == nil)
    }
}

struct MicrophoneLevelMeterTests {
    private func add(_ level: Float, seconds: Double, to meter: inout MicrophoneLevelMeter) {
        meter.add([Float](repeating: level, count: Int(seconds * 48_000))[...], sampleRate: 48_000)
    }

    @Test func aWindowOfSteadySoundHasItsLevel() throws {
        var meter = MicrophoneLevelMeter()
        add(0.5, seconds: 0.05, to: &meter)

        let measured = meter.level(at: 0)
        let level = try #require(measured)
        #expect(abs(level - 0.5) < 0.001)
    }

    @Test func aWindowThatIsNotFullIsNotALevelYet() {
        var meter = MicrophoneLevelMeter()
        add(0.5, seconds: 0.04, to: &meter)

        #expect(meter.level(at: 0) == nil)
        add(0.5, seconds: 0.01, to: &meter)
        #expect(meter.level(at: 0) != nil)
    }

    @Test func theLoudestWindowSinceTheLastLevelWins() throws {
        var meter = MicrophoneLevelMeter()
        for level: Float in [0.1, 0.5, 0.2] {
            add(level, seconds: 0.05, to: &meter)
        }

        let measured = meter.level(at: 0)
        let level = try #require(measured)
        #expect(abs(level - 0.5) < 0.001)
    }

    @Test func levelsComeAtMostTwentyTimesASecond() {
        var meter = MicrophoneLevelMeter()
        add(0.5, seconds: 0.05, to: &meter)
        #expect(meter.level(at: 1.0) != nil)

        add(0.5, seconds: 0.05, to: &meter)
        #expect(meter.level(at: 1.02) == nil)
        #expect(meter.level(at: 1.05) != nil)
        #expect(meter.level(at: 1.2) == nil)
    }

    @Test func whatIsNotANumberCountsAsSilenceAndLoudnessStopsAtFullScale() {
        var meter = MicrophoneLevelMeter()
        add(.nan, seconds: 0.05, to: &meter)
        add(4, seconds: 0.05, to: &meter)

        let measured = meter.level(at: 0)
        #expect(measured == 1)
    }
}
