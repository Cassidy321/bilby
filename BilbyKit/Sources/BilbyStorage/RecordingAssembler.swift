import BilbyCore
import Foundation
import os

public enum RecordingAssemblyError: Error, Equatable {
    case inUse
    case recordingChanged
    case tracksMissing
}

public typealias RecordingAssembly =
    @Sendable (_ id: UUID, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Meeting

public struct RecordingAssembler: Sendable {
    enum Step: Hashable, Sendable {
        case closed
        case written
        case moved
        case saved
        case erased
    }

    public let store: MeetingStore
    private let reached: @Sendable (Step) throws -> Void
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "assembly")

    public init(store: MeetingStore) {
        self.init(store: store, reached: { _ in })
    }

    init(store: MeetingStore, reached: @escaping @Sendable (Step) throws -> Void) {
        self.store = store
        self.reached = reached
    }

    @discardableResult
    public func assemble(
        _ id: UUID, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Meeting {
        _ = try await store.recording(for: id)
        guard let lock = try FolderLock(store.folder(for: id)) else { throw RecordingAssemblyError.inUse }
        defer { withExtendedLifetime(lock) {} }
        return try await assembleAlone(id, progress: progress)
    }

    private func assembleAlone(_ id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> Meeting {
        let meeting = try await store.meeting(id)
        let recording = try await store.recording(for: id)
        guard !meeting.isReadOnly, !recording.isReadOnly else { throw MeetingStoreError.newerFormat(id) }
        let source = try await AudioWork().source(of: recording, in: store.folder(for: id))
        guard meeting.duration == 0 else {
            guard source.files.isEmpty || destinations(for: source.tracks.keys, id).allSatisfy(exists) else {
                throw RecordingAssemblyError.tracksMissing
            }
            erase(source)
            return meeting
        }
        guard source.duration > 0 else { throw AudioTranscoderError.noAudioTrack }
        if !recording.hasStopped {
            let callWasHeard = try recording.heardNothingFromTheCall && source.hasSound(on: .system)
            try await store.updateRecording(id) {
                $0.stop(.interrupted, at: source.duration)
                if callWasHeard { $0.heardNothingFromTheCall = false }
            }
        }
        try reached(.closed)

        removePartials(for: id)
        defer { removePartials(for: id) }
        try await write(source, for: id, progress: AssemblyProgress(report: progress))
        try reached(.written)

        guard try await store.recording(for: id).segments == recording.segments,
            try await AudioWork().source(of: recording, in: store.folder(for: id)) == source
        else { throw RecordingAssemblyError.recordingChanged }
        try Task.checkCancellation()
        for destination in destinations(for: source.tracks.keys, id) {
            try DurableFile.move(AudioTranscoder.partialURL(for: destination), to: destination)
            try reached(.moved)
        }
        try DurableFile.flushToDrive(folder: store.folder(for: id))

        let assembled = try await store.update(id) {
            $0.duration = source.duration
            $0.origin.fileSize = source.bytes
            if $0.transcription.state == .failed { $0.transcription = TranscriptionStatus(state: .none) }
        }
        try reached(.saved)
        erase(source)
        progress(1)
        return assembled
    }

    private func write(_ source: RecordingSource, for id: UUID, progress: AssemblyProgress) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (track, segments) in source.tracks {
                let partial = AudioTranscoder.partialURL(for: store.url(of: track, for: id))
                group.addTask {
                    try await AudioWork().writeTrack(segments, lasting: source.duration, to: partial) {
                        progress.update(track == .microphone ? .microphone : .call, to: $0)
                    }
                }
            }
            let partial = AudioTranscoder.partialURL(for: store.audioURL(for: id))
            group.addTask {
                try await AudioWork().writeMix(of: source, to: partial, progress: progress)
            }
            for try await _ in group {}
        }
    }

    private func destinations(for tracks: some Sequence<Recording.Track>, _ id: UUID) -> [URL] {
        tracks.map { store.url(of: $0, for: id) } + [store.audioURL(for: id)]
    }

    private func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    private func removePartials(for id: UUID) {
        for destination in destinations(for: Recording.Track.allCases, id) {
            let partial = AudioTranscoder.partialURL(for: destination)
            for folder in [store.folder(for: id), store.deletedFolder(for: id)] {
                try? FileManager.default.removeItem(at: folder.appending(path: partial.lastPathComponent))
            }
        }
    }

    private func erase(_ source: RecordingSource) {
        do {
            for file in source.files {
                try FileManager.default.removeItem(at: file)
                try reached(.erased)
            }
        } catch {
            logger.error("Recorded segments left behind: \(error)")
        }
    }
}

struct RecordingSource: Equatable, Sendable {
    let files: [URL]
    let bytes: Int64
    let tracks: [Recording.Track: [TrackSegment]]
    let cuts: [TimeInterval]
    let microphoneCuts: [TimeInterval]

    var duration: TimeInterval {
        tracks.values.joined().map(\.end).max() ?? 0
    }

    func hasSound(on track: Recording.Track) throws -> Bool {
        try tracks[track, default: []].contains { try $0.hasSound() }
    }
}

extension AudioWork {
    private static let longestRecording: TimeInterval = 7 * 24 * 3_600

    func source(of recording: Recording, in folder: URL) throws -> RecordingSource {
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        let written = recording.segments.filter { names.contains($0.file) }
        let files = written.map { folder.appending(path: $0.file) }
        var tracks: [Recording.Track: [TrackSegment]] = [:]
        for (segment, file) in zip(written, files) {
            guard file.pathExtension == "caf" else {
                throw AudioTranscoderError.unreadable("Not a segment: \(segment.file)")
            }
            guard let opened = try open(segment, at: file) else { continue }
            guard opened.start > -1, opened.end < Self.longestRecording else {
                throw AudioTranscoderError.unreadable("\(segment.file) starts at \(segment.start) s")
            }
            tracks[segment.track, default: []].append(opened)
        }
        let bytes = try files.reduce(Int64(0)) { total, file in
            total + (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64 ?? 0)
        }
        return RecordingSource(
            files: files, bytes: bytes, tracks: tracks, cuts: recording.cuts,
            microphoneCuts: recording.microphoneCuts)
    }

    private func open(_ segment: Recording.Segment, at file: URL) throws -> TrackSegment? {
        do {
            return try TrackSegment(reading: file, from: segment.start)
        } catch let error as AudioTranscoderError {
            throw error
        } catch {
            throw AudioTranscoderError.unreadable("\(segment.file): \(error)")
        }
    }

    func writeTrack(
        _ segments: [TrackSegment], lasting duration: TimeInterval, to url: URL, progress: (Double) -> Void
    ) async throws {
        let rate = Int(AudioFormat.playback.sampleRate)
        let count = Int((duration * Double(rate)).rounded())
        let reader = TrackReader(segments, rate: rate)
        try await writeM4A(to: url, count: count) { writer in
            for start in stride(from: 0, to: count, by: rate) {
                try Task.checkCancellation()
                let block = start..<min(start + rate, count)
                try await writer.append(try reader.samples(in: block))
                progress(Double(block.upperBound) / Double(count))
            }
        }
    }

    func writeMix(of source: RecordingSource, to url: URL, progress: AssemblyProgress) async throws {
        let microphone = source.tracks[.microphone] ?? []
        let call = source.tracks[.system] ?? []
        let voiceCount = Int((source.duration * Double(EchoRemover.sampleRate)).rounded())
        let voice = try cleanVoice(
            microphone: microphone, call: call, slices: VoiceCleaner.slices(of: voiceCount, cutAt: source.cuts),
            in: url.deletingLastPathComponent()
        ) { progress.update(.voice, to: $0) }
        let voiceGains = Leveling.gains(
            of: voice.levels, from: VoiceCleaner.levelCuts(at: source.microphoneCuts))
        let callLevels = try levels(of: call, count: voiceCount)
        let callGain = Leveling.gain(after: callLevels, before: callLevels) ?? 1
        let count = Int((source.duration * AudioFormat.playback.sampleRate).rounded())
        try await writeM4A(to: url, count: count) { writer in
            try await mix(
                voice, microphone: microphone, call: call, voiceGains: voiceGains, callGain: callGain, count: count,
                to: writer
            ) { progress.update(.mix, to: $0) }
        }
    }

    private func writeM4A(to url: URL, count: Int, _ fill: (M4AWriter) async throws -> Void) async throws {
        try await encode(to: url, as: .playback, fill)
        try DurableFile.flushToDrive(file: url)
        try checkM4A(at: url, count: count)
    }

    func encode(to url: URL, as format: AudioFormat, _ fill: (M4AWriter) async throws -> Void) async throws {
        let writer = try M4AWriter(creating: url, format: format)
        do {
            try await fill(writer)
        } catch {
            writer.cancel()
            throw error
        }
        try await writer.finish()
    }

    func checkM4A(at url: URL, count: Int) throws {
        let rate = Int(AudioFormat.playback.sampleRate)
        guard let written = try TrackSegment(reading: url), abs(written.frames - count) <= rate / 10 else {
            throw AudioTranscoderError.unwritable("\(url.lastPathComponent) is incomplete")
        }
        let reader = TrackReader([written], rate: rate)
        for start in stride(from: 0, to: written.frames, by: rate) {
            try Task.checkCancellation()
            _ = try reader.samples(in: start..<min(start + rate, written.frames))
        }
    }
}

enum AssemblyPart: WeightedPart {
    case microphone
    case call
    case voice
    case mix

    var weight: Double {
        switch self {
        case .microphone, .call: 0.15
        case .voice, .mix: 0.35
        }
    }
}

typealias AssemblyProgress = SharedProgress<AssemblyPart>

protocol WeightedPart: Hashable, Sendable {
    var weight: Double { get }
}

final class SharedProgress<Part: WeightedPart>: Sendable {
    private struct State {
        var parts: [Part: Double] = [:]
        var reported = 0.0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let report: @Sendable (Double) -> Void

    init(report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func update(_ part: Part, to value: Double) {
        state.withLock { state in
            state.parts[part] = value
            let done = state.parts.reduce(0) { $0 + $1.key.weight * $1.value }
            guard done - state.reported >= 0.01 else { return }
            state.reported = done
            report(min(done, 1))
        }
    }
}
