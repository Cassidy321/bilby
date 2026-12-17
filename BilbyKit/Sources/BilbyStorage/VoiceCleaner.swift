import BilbyCore
import Foundation

struct CleanedVoice {
    let samples: SampleFile
    let levels: EchoLevels
}

extension Recording {
    var microphoneCuts: [TimeInterval] {
        segments.filter { $0.track == .microphone }.map(\.start) + gaps.filter { $0.track == .microphone }.map(\.start)
    }

    var cuts: [TimeInterval] {
        segments.filter { $0.track == .system }.map(\.start) + microphoneCuts
    }
}

enum VoiceCleaner {
    static func levelCuts(at times: [TimeInterval]) -> [Int] {
        times.map { Int(($0 * Double(SpeechFinder.levelsPerSecond)).rounded()) }
    }

    static func slices(of count: Int, cutAt times: [TimeInterval]) -> [Range<Int>] {
        let duration = Double(count) / Double(EchoRemover.sampleRate)
        let cuts = levelCuts(at: times.filter { $0 > 0 && $0 < duration })
        return (0..<count).split(at: cuts.map { $0 * PowerMeter.frame })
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
    func shifted(by offset: Int) -> Range<Int> {
        lowerBound + offset..<upperBound + offset
    }

    func split(at cuts: [Int]) -> [Range<Int>] {
        let bounds = [lowerBound] + Set(cuts).filter { $0 > lowerBound && $0 < upperBound }.sorted() + [upperBound]
        return zip(bounds, bounds.dropFirst()).map { $0..<$1 }
    }
}
