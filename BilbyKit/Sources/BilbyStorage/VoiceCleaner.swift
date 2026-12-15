import Foundation

struct CleanedVoice {
    let samples: SampleFile
    let levels: EchoLevels
}

enum VoiceCleaner {
    static func slices(of count: Int, startingAt starts: [TimeInterval]) -> [Range<Int>] {
        let duration = Double(count) / Double(EchoRemover.sampleRate)
        let cuts = starts.filter { $0 > 0 && $0 < duration }.map { start in
            Int((start * Double(SpeechFinder.levelsPerSecond)).rounded()) * PowerMeter.frame
        }
        let bounds = [0] + Set(cuts).filter { $0 > 0 && $0 < count }.sorted() + [count]
        return zip(bounds, bounds.dropFirst()).map { $0..<$1 }
    }
}

extension AudioWork {
    func cleanVoice(
        microphone: [TrackSegment], call: [TrackSegment], slices: [Range<Int>], in folder: URL,
        progress: (Double) -> Void
    ) throws -> CleanedVoice {
        let microphone = TrackReader(microphone, rate: EchoRemover.sampleRate)
        let call = TrackReader(call, rate: EchoRemover.sampleRate)
        let voice = try SampleFile(in: folder)
        let total = slices.last?.upperBound ?? 0
        var before: [Float] = []
        var after: [Float] = []
        for slice in slices {
            let levels = try removeEcho(
                count: slice.count,
                microphone: { try microphone.samples(in: $0.shifted(by: slice.lowerBound)) },
                call: { try call.samples(in: $0.shifted(by: slice.lowerBound)) },
                write: { samples in
                    try voice.append(samples)
                    progress(Double(voice.count) / Double(total))
                })
            before += levels.before
            after += levels.after
        }
        return CleanedVoice(samples: voice, levels: EchoLevels(before: before, after: after))
    }
}

extension Range<Int> {
    fileprivate func shifted(by offset: Int) -> Range<Int> {
        lowerBound + offset..<upperBound + offset
    }
}
