import AVFoundation

public enum SpeechSampleError: Error, Equatable {
    case nothingSpoken
}

@MainActor
public enum SpeechSample {
    public static func write(_ text: String, language: String, to url: URL) async throws {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "en-US")
        try? FileManager.default.removeItem(at: url)
        let writer = SampleWriter(url: url)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                guard pcm.frameLength > 0 else {
                    if let result = writer.finish() {
                        continuation.resume(with: result)
                    }
                    return
                }
                writer.append(pcm)
            }
        }
        withExtendedLifetime(synthesizer) {}
    }
}

private final class SampleWriter {
    private let url: URL
    private var file: AVAudioFile?
    private var failure: (any Error)?
    private var finished = false

    init(url: URL) {
        self.url = url
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard failure == nil, !finished else { return }
        do {
            if file == nil {
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: buffer.format.sampleRate,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 32_000,
                ]
                file = try AVAudioFile(
                    forWriting: url, settings: settings, commonFormat: buffer.format.commonFormat,
                    interleaved: buffer.format.isInterleaved)
            }
            try file?.write(from: buffer)
        } catch {
            failure = error
        }
    }

    func finish() -> Result<Void, any Error>? {
        guard !finished else { return nil }
        finished = true
        if let failure { return .failure(failure) }
        guard let file, file.length > 0 else { return .failure(SpeechSampleError.nothingSpoken) }
        self.file = nil
        return .success(())
    }
}
