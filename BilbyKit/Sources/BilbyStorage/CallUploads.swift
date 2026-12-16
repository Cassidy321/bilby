import Accelerate
import BilbyCore
import Foundation

public struct CallUpload: Sendable {
    public struct Chunk: Sendable {
        public let file: URL
        public let range: ClosedRange<TimeInterval>

        public init(file: URL, range: ClosedRange<TimeInterval>) {
            self.file = file
            self.range = range
        }
    }

    public let track: Recording.Track
    public let map: TimeMap
    public let chunks: [Chunk]

    public init(track: Recording.Track, map: TimeMap, chunks: [Chunk]) {
        self.track = track
        self.map = map
        self.chunks = chunks
    }
}

public typealias CallPreparation =
    @Sendable (
        _ id: UUID, _ store: MeetingStore, _ limit: Int?, _ folder: URL,
        _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [CallUpload]

public enum CallUploads {
    public static func prepare(
        _ id: UUID, from store: MeetingStore, limit: Int?, in folder: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> [CallUpload] {
        let segments = (try? await store.recording(for: id))?.segments ?? []
        let sound = try await AudioWork().sound(of: id, in: store, segments: segments)
        let output = UploadOutput(folder: folder, limit: limit)
        let shared = SharedProgress<PreparationPart>(report: progress)
        let uploads = try await withThrowingTaskGroup(of: CallUpload?.self) { group in
            group.addTask { try await AudioWork().uploadVoice(of: sound, to: output, progress: shared) }
            group.addTask { try await AudioWork().uploadCall(of: sound, to: output, progress: shared) }
            return try await group.reduce(into: [Recording.Track: CallUpload]()) { uploads, upload in
                if let upload { uploads[upload.track] = upload }
            }
        }
        progress(1)
        return Recording.Track.allCases.compactMap { uploads[$0] }
    }
}

enum PreparationPart: WeightedPart {
    case cleaning
    case voice
    case listening
    case call

    var weight: Double {
        switch self {
        case .cleaning: 0.6
        case .voice: 0.2
        case .listening, .call: 0.1
        }
    }
}

struct CallSound: Sendable {
    let microphone: TrackSegment?
    let call: TrackSegment?
    let starts: [TimeInterval]
    let microphoneStarts: [TimeInterval]

    var count: Int {
        let duration = [microphone, call].compactMap { $0?.duration }.max() ?? 0
        return Int((duration * Double(EchoRemover.sampleRate)).rounded())
    }
}

struct UploadOutput: Sendable {
    let folder: URL
    let limit: Int?
}

extension AudioWork {
    func sound(of id: UUID, in store: MeetingStore, segments: [Recording.Segment]) throws -> CallSound {
        func track(_ track: Recording.Track) throws -> TrackSegment? {
            let file = store.url(of: track, for: id)
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            guard let segment = try? TrackSegment(reading: file) else { throw AudioTranscoderError.noAudioTrack }
            return segment
        }
        let sound = CallSound(
            microphone: try track(.microphone), call: try track(.system), starts: segments.map(\.start),
            microphoneStarts: segments.filter { $0.track == .microphone }.map(\.start))
        guard sound.count > 0 else { throw AudioTranscoderError.noAudioTrack }
        return sound
    }

    func uploadVoice(
        of sound: CallSound, to output: UploadOutput, progress: SharedProgress<PreparationPart>
    ) async throws -> CallUpload? {
        guard let microphone = sound.microphone else { return nil }
        let voice = try cleanVoice(
            microphone: [microphone], call: [sound.call].compactMap { $0 },
            slices: VoiceCleaner.slices(of: sound.count, startingAt: sound.starts), in: output.folder
        ) { progress.update(.cleaning, to: $0) }
        let levels = voice.levels
        let starts = sound.microphoneStarts.map { Int(($0 * Double(SpeechFinder.levelsPerSecond)).rounded()) }
        guard let speech = SpeechFinder.speech(in: levels.after, beforeEchoRemoval: levels.before, from: starts)
        else { return nil }
        let gains = Envelope(values: Leveling.gains(of: levels, from: starts))
        func samples(_ range: Range<Int>) throws -> [Float] {
            vDSP.multiply(try voice.samples.samples(in: range), gains.samples(in: range, rate: EchoRemover.sampleRate))
        }
        return try await upload(
            .microphone, speech.map, levels: levels.after, count: sound.count, to: output, samples: samples
        ) { progress.update(.voice, to: $0) }
    }

    func uploadCall(
        of sound: CallSound, to output: UploadOutput, progress: SharedProgress<PreparationPart>
    ) async throws -> CallUpload? {
        guard let call = sound.call else { return nil }
        let levels = try levels(of: [call], count: sound.count) { progress.update(.listening, to: $0) }
        guard let speech = SpeechFinder.speech(in: levels) else { return nil }
        let gain = Leveling.gain(after: levels, before: levels) ?? 1
        let reader = TrackReader([call], rate: EchoRemover.sampleRate)
        func samples(_ range: Range<Int>) throws -> [Float] {
            vDSP.multiply(gain, try reader.samples(in: range))
        }
        return try await upload(
            .system, speech.map, levels: levels, count: sound.count, to: output, samples: samples
        ) { progress.update(.call, to: $0) }
    }

    private func upload(
        _ track: Recording.Track, _ map: TimeMap, levels: [Float], count: Int, to output: UploadOutput,
        samples: (Range<Int>) throws -> [Float], progress: (Double) -> Void
    ) async throws -> CallUpload {
        let duration = map.uploadDuration
        let size = Int(duration * Double(AudioFormat.upload.bitRate) / 8)
        let cuts = ChunkPlanner.targetCuts(duration: duration, size: size, limit: output.limit).map {
            map.cut(
                around: $0, within: ChunkPlanner.reach(limit: output.limit), levels: levels,
                framesPerSecond: SpeechFinder.levelsPerSecond)
        }
        let ranges = ChunkPlanner.ranges(duration: duration, cuts: cuts)
        let total = Double(position(duration))
        var chunks: [CallUpload.Chunk] = []
        for (index, range) in ranges.enumerated() {
            let file = output.folder.appending(path: "\(track.rawValue)-\(index + 1).m4a")
            let part = position(range.lowerBound)..<position(range.upperBound)
            try await encode(to: file, as: .upload) { writer in
                var written = part.lowerBound
                for piece in pieces(of: map, in: part).map({ $0.clamped(to: 0..<count) }) {
                    for start in stride(from: piece.lowerBound, to: piece.upperBound, by: EchoRemover.sampleRate) {
                        try Task.checkCancellation()
                        let block = start..<min(start + EchoRemover.sampleRate, piece.upperBound)
                        try await writer.append(Leveling.softened(try samples(block)))
                        written += block.count
                        progress(Double(written) / total)
                    }
                }
            }
            chunks.append(CallUpload.Chunk(file: file, range: range))
        }
        return CallUpload(track: track, map: map, chunks: chunks)
    }

    private func pieces(of map: TimeMap, in part: Range<Int>) -> [Range<Int>] {
        map.passages.compactMap { passage in
            let start = position(passage.uploadStart)
            let piece = (start..<start + position(passage.duration)).clamped(to: part)
            return piece.isEmpty ? nil : piece.shifted(by: position(passage.callStart) - start)
        }
    }

    private func position(_ time: TimeInterval) -> Int {
        Int((time * Double(EchoRemover.sampleRate)).rounded())
    }
}
