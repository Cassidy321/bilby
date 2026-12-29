import AVFoundation
import os

public enum SpeechSampleError: Error, Equatable {
    case nothingSpoken
}

public enum SpeechSample {
    public static func write(_ text: String, language: String, to url: URL) async throws {
        let partial = url.deletingLastPathComponent().appending(path: "\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: partial) }
        try await speak(text, language: language, to: partial)
        guard rename(partial.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func speak(_ text: String, language: String, to url: URL) async throws {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        let spoken = AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(language) }?.language
        utterance.voice = AVSpeechSynthesisVoice(language: spoken ?? "en-US")
        let (answers, answer) = AsyncStream.makeStream(of: Result<Void, any Error>.self)
        let recorder = SpeechRecorder(url: url) { answer.yield($0) }
        synthesizer.delegate = recorder
        synthesizer.write(utterance) { recorder.receive($0) }
        let result = await answers.first { _ in true }
        withExtendedLifetime((synthesizer, recorder)) {}
        guard let result else { throw CancellationError() }
        try result.get()
    }
}

final class SpeechRecorder: NSObject, AVSpeechSynthesizerDelegate {
    private struct State {
        var file: AVAudioFile?
        var failure: (any Error)?
        var isFinished = false
    }

    private let url: URL
    private let completion: @Sendable (Result<Void, any Error>) -> Void
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(url: URL, completion: @escaping @Sendable (Result<Void, any Error>) -> Void) {
        self.url = url
        self.completion = completion
    }

    func receive(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        if pcm.frameLength > 0 {
            append(pcm)
        } else {
            finish()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish()
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        state.withLockUnchecked { state in
            guard state.failure == nil, !state.isFinished else { return }
            do {
                let file = try state.file ?? Self.file(at: url, for: buffer.format)
                state.file = file
                try file.write(from: buffer)
            } catch {
                state.failure = error
            }
        }
    }

    private func finish() {
        let result: Result<Void, any Error>? = state.withLockUnchecked { state in
            guard !state.isFinished else { return nil }
            state.isFinished = true
            let isEmpty = (state.file?.length ?? 0) == 0
            state.file = nil
            if let failure = state.failure { return .failure(failure) }
            return isEmpty ? .failure(SpeechSampleError.nothingSpoken) : .success(())
        }
        if let result { completion(result) }
    }

    private static func file(at url: URL, for format: AVAudioFormat) throws -> AVAudioFile {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        return try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }
}
