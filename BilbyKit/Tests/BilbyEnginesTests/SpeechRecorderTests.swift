import AVFoundation
import Foundation
import Testing
import os

@testable import BilbyEngines

@Suite(.serialized)
struct SpeechRecorderTests {
    private let url = URL.temporaryDirectory.appending(path: "speech-\(UUID().uuidString).m4a")
    private let synthesizer = AVSpeechSynthesizer()
    private let utterance = AVSpeechUtterance(string: "")

    @Test func theEndOfTheSpeechIsEnoughWithoutAnEmptyBuffer() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let answers = OSAllocatedUnfairLock(initialState: [Result<Void, any Error>]())
        let recorder = SpeechRecorder(url: url) { answer in answers.withLock { $0.append(answer) } }

        recorder.receive(try buffer(frames: 22_050))
        #expect(answers.withLock { $0.isEmpty })
        recorder.speechSynthesizer(synthesizer, didFinish: utterance)

        let results = answers.withLock { $0 }
        #expect(results.count == 1)
        try results.first?.get()
        #expect(try AVAudioFile(forReading: url).length > 0)
    }

    @Test func anEmptyBufferThenTheEndOfTheSpeechAnswerOnce() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let answers = OSAllocatedUnfairLock(initialState: [Result<Void, any Error>]())
        let recorder = SpeechRecorder(url: url) { answer in answers.withLock { $0.append(answer) } }

        recorder.receive(try buffer(frames: 22_050))
        recorder.receive(try buffer(frames: 0))
        recorder.speechSynthesizer(synthesizer, didFinish: utterance)

        let results = answers.withLock { $0 }
        #expect(results.count == 1)
        try results.first?.get()
    }

    @Test func aSpeechWithoutSoundFails() {
        let answers = OSAllocatedUnfairLock(initialState: [Result<Void, any Error>]())
        let recorder = SpeechRecorder(url: url) { answer in answers.withLock { $0.append(answer) } }

        recorder.speechSynthesizer(synthesizer, didCancel: utterance)

        let results = answers.withLock { $0 }
        #expect(results.count == 1)
        #expect(throws: SpeechSampleError.nothingSpoken) { try results.first?.get() }
    }

    private func buffer(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frames, 1)))
        buffer.frameLength = frames
        return buffer
    }
}
