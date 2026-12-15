import BilbyCore
import BilbyStorage
import Foundation
import os

public struct UploadPlan: Hashable, Sendable {
    public var sizes: [Int64]
    public var cuts: [TimeInterval]

    public init(sizes: [Int64], cuts: [TimeInterval] = []) {
        self.sizes = sizes
        self.cuts = cuts
    }

    public var total: Int64 { sizes.reduce(0, +) }
    public var chunks: Int { sizes.count }

    func sent(chunk: Int, share: Double) -> Int64 {
        sizes.prefix(chunk - 1).reduce(0, +) + Int64(Double(sizes[chunk - 1]) * share)
    }
}

public enum TranscriptionPhase: Hashable, Sendable {
    case preparing(Double)
    case uploading(sent: Int64, chunk: Int, plan: UploadPlan)
    case transcribing(chunk: Int, plan: UploadPlan)
}

public enum TranscriberError: Error, Equatable {
    case alreadyRunning(UUID)
    case audioMissing(UUID)
}

extension TranscriptionFailure {
    public init(_ error: any Error) {
        self =
            switch error {
            case let error as EngineError: error.failure
            case TranscriberError.alreadyRunning: .alreadyRunning
            case TranscriberError.audioMissing, AudioTranscoderError.noAudioTrack: .audioUnreadable
            default: .local
            }
    }
}

extension TranscriptionStatus {
    public static func failed(_ error: any Error, engineID: UUID?) -> TranscriptionStatus {
        TranscriptionStatus(
            state: .failed, error: TranscriptionFailure(error), httpStatus: (error as? EngineError)?.status,
            engineID: engineID)
    }
}

private final class RunningTranscriptions: Sendable {
    private let ids = OSAllocatedUnfairLock(initialState: Set<UUID>())

    func start(_ id: UUID) -> Bool {
        ids.withLock { $0.insert(id).inserted }
    }

    func finish(_ id: UUID) {
        ids.withLock { _ = $0.remove(id) }
    }
}

private struct UploadChunk: Sendable {
    let file: URL
    let offset: TimeInterval
}

private final class WaitClock: Sendable {
    private let sentAt = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

    func uploadFinished() {
        sentAt.withLock { $0 = .now }
    }

    var elapsed: TimeInterval {
        (ContinuousClock.now - sentAt.withLock { $0 }) / .seconds(1)
    }
}

public struct Transcriber: Sendable {
    public let store: MeetingStore
    public let client: EngineClient
    public let workFolder: URL
    public let convert: AudioConversion
    private let running = RunningTranscriptions()

    public init(
        store: MeetingStore, client: EngineClient = EngineClient(), workFolder: URL? = nil,
        convert: @escaping AudioConversion = AudioTranscoder.transcode
    ) {
        self.store = store
        self.client = client
        self.convert = convert
        self.workFolder =
            workFolder
            ?? FileManager.default.temporaryDirectory.appending(path: "bilby-upload", directoryHint: .isDirectory)
    }

    public func removeLeftovers() async {
        try? FileManager.default.removeItem(at: workFolder)
    }

    public func transcribe(
        _ meeting: Meeting,
        with endpoint: Endpoint,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void = { _ in }
    ) async throws -> Meeting {
        guard running.start(meeting.id) else { throw TranscriberError.alreadyRunning(meeting.id) }
        defer { running.finish(meeting.id) }
        let engineID = endpoint.engine.id
        let folder = workFolder.appending(
            path: "\(meeting.id.uuidString)/\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

        do {
            try await save(TranscriptionStatus(state: .running, engineID: engineID), of: meeting)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let (chunks, plan) = try await prepare(
                meeting, limit: endpoint.engine.uploadLimit, in: folder, phase: phase)
            var parts: [(offset: TimeInterval, response: TranscriptionResponse, body: Data)] = []
            var elapsed: TimeInterval = 0
            for (index, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let wait = WaitClock()
                let result = try await client.transcribe(
                    file: chunk.file, with: endpoint, workFolder: folder,
                    onUpload: Self.uploadReporter(chunk: index + 1, plan: plan, wait: wait, phase: phase))
                elapsed += wait.elapsed
                parts.append((chunk.offset, result.response, result.body))
            }
            let merged = ChunkPlanner.merge(parts.map { ($0.offset, $0.response) })
            let transcript = Transcript(
                createdAt: Date(),
                engine: EngineReference(
                    name: endpoint.engine.name, baseURL: endpoint.account.baseURL, model: endpoint.engine.model),
                language: merged.language,
                timing: merged.timing,
                segments: merged.segments
            )
            try await store.saveTranscript(
                transcript, responses: parts.map { EngineResponse(offset: $0.offset, body: $0.body) }, for: meeting.id)
            let result = TranscriptionResult(
                engine: transcript.engine, timing: transcript.timing,
                voices: parts.count == 1 ? transcript.voices : nil, finishedAt: transcript.createdAt, elapsed: elapsed)
            return try await save(TranscriptionStatus(state: .done, engineID: engineID, result: result), of: meeting)
        } catch {
            guard error is CancellationError || Task.isCancelled else {
                _ = try? await save(.failed(error, engineID: engineID), of: meeting)
                throw error
            }
            _ = try? await save(TranscriptionStatus(state: .none, engineID: engineID), of: meeting)
            throw CancellationError()
        }
    }

    private func prepare(
        _ meeting: Meeting,
        limit: Int?,
        in folder: URL,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) async throws -> (chunks: [UploadChunk], plan: UploadPlan) {
        let audio = store.audioURL(for: meeting.id)
        guard FileManager.default.fileExists(atPath: audio.path) else {
            throw TranscriberError.audioMissing(meeting.id)
        }
        let duration = try await AudioTranscoder.duration(of: audio)
        let expectedSize = Int(duration * Double(AudioFormat.upload.bitRate) / 8)
        let targets = ChunkPlanner.targetCuts(duration: duration, size: expectedSize, limit: limit)

        var cuts: [TimeInterval] = []
        for target in targets {
            cuts.append(try await AudioAnalysis.quietestPoint(in: audio, around: target, within: 30))
        }
        let ranges = ChunkPlanner.ranges(duration: duration, cuts: cuts)
        var chunks: [UploadChunk] = []
        var plan = UploadPlan(sizes: [], cuts: cuts)
        for (index, range) in ranges.enumerated() {
            let file = folder.appending(path: "chunk-\(index + 1).m4a")
            _ = try await convert(audio, file, .upload, ranges.count > 1 ? range : nil) { done in
                phase(.preparing((Double(index) + done) / Double(ranges.count)))
            }
            chunks.append(UploadChunk(file: file, offset: range.lowerBound))
            plan.sizes.append(Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
        }
        return (chunks, plan)
    }

    private static func uploadReporter(
        chunk: Int, plan: UploadPlan, wait: WaitClock, phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) -> @Sendable (Int64, Int64) -> Void {
        phase(.uploading(sent: plan.sent(chunk: chunk, share: 0), chunk: chunk, plan: plan))
        let lastPercent = OSAllocatedUnfairLock(initialState: -1)
        return { sent, total in
            guard total > 0 else { return }
            let percent = Int(sent * 100 / total)
            let isNews = lastPercent.withLock { last in
                defer { last = max(last, percent) }
                return percent > last
            }
            guard isNews else { return }
            if sent >= total {
                wait.uploadFinished()
                phase(.transcribing(chunk: chunk, plan: plan))
            } else {
                let share = Double(sent) / Double(total)
                phase(.uploading(sent: plan.sent(chunk: chunk, share: share), chunk: chunk, plan: plan))
            }
        }
    }

    @discardableResult
    private func save(_ status: TranscriptionStatus, of meeting: Meeting) async throws -> Meeting {
        try await store.update(meeting.id) { $0.transcription = $0.transcription.replaced(by: status) }
    }
}
