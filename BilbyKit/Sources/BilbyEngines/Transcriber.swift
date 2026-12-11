import BilbyCore
import BilbyStorage
import Foundation
import os

public enum TranscriptionPhase: Hashable, Sendable {
    case preparing(Double)
    case uploading(sent: Int64, total: Int64, chunk: Int, chunks: Int)
    case transcribing(chunk: Int, chunks: Int)
}

public enum TranscriberError: Error, Equatable {
    case alreadyRunning(UUID)
}

private actor RunningTranscriptions {
    private var ids: Set<UUID> = []

    func start(_ id: UUID) -> Bool {
        ids.insert(id).inserted
    }

    func finish(_ id: UUID) {
        ids.remove(id)
    }
}

public struct Transcriber: Sendable {
    public let store: MeetingStore
    public let client: EngineClient
    public let workFolder: URL
    private let running = RunningTranscriptions()

    public init(store: MeetingStore, client: EngineClient = EngineClient(), workFolder: URL? = nil) {
        self.store = store
        self.client = client
        self.workFolder =
            workFolder
            ?? FileManager.default.temporaryDirectory.appending(path: "bilby-upload", directoryHint: .isDirectory)
    }

    public func transcribe(
        _ meeting: Meeting,
        with endpoint: Endpoint,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void = { _ in }
    ) async throws -> Transcript {
        guard await running.start(meeting.id) else { throw TranscriberError.alreadyRunning(meeting.id) }
        defer { Task { await running.finish(meeting.id) } }
        try await setStatus(.running, of: meeting, endpoint: endpoint)
        let folder = workFolder.appending(
            path: "\(meeting.id.uuidString)/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        do {
            let chunks = try await prepare(meeting, limit: endpoint.engine.uploadLimit, in: folder, phase: phase)
            var parts: [(offset: TimeInterval, response: TranscriptionResponse, body: Data)] = []
            for (index, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let result = try await client.transcribe(
                    file: chunk.file, with: endpoint, workFolder: folder,
                    onUpload: Self.uploadReporter(chunk: index + 1, of: chunks.count, phase: phase))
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
            try await setStatus(.done, of: meeting, endpoint: endpoint)
            return transcript
        } catch is CancellationError {
            try? await setStatus(.none, of: meeting, endpoint: endpoint)
            throw CancellationError()
        } catch {
            try? await setStatus(
                .failed, error: (error as? EngineError)?.failure ?? .local, of: meeting, endpoint: endpoint)
            throw error
        }
    }

    private func prepare(
        _ meeting: Meeting,
        limit: Int?,
        in folder: URL,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) async throws -> [(file: URL, offset: TimeInterval)] {
        let audio = store.audioURL(for: meeting.id)
        let duration = try await AudioTranscoder.duration(of: audio)
        let expectedSize = Int(duration * Double(AudioFormat.upload.bitRate) / 8)
        let targets = ChunkPlanner.targetCuts(duration: duration, size: expectedSize, limit: limit)

        var cuts: [TimeInterval] = []
        for target in targets {
            cuts.append(try await AudioAnalysis.quietestPoint(in: audio, around: target, within: 30))
        }
        let ranges = ChunkPlanner.ranges(duration: duration, cuts: cuts)
        var chunks: [(file: URL, offset: TimeInterval)] = []
        for (index, range) in ranges.enumerated() {
            let file = folder.appending(path: "chunk-\(index + 1).m4a")
            _ = try await AudioTranscoder.transcode(
                audio, to: file, format: .upload, range: ranges.count > 1 ? range : nil
            ) { done in phase(.preparing((Double(index) + done) / Double(ranges.count))) }
            chunks.append((file, range.lowerBound))
        }
        return chunks
    }

    private static func uploadReporter(
        chunk: Int, of chunks: Int, phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) -> @Sendable (Int64, Int64) -> Void {
        phase(.uploading(sent: 0, total: 0, chunk: chunk, chunks: chunks))
        let lastPercent = OSAllocatedUnfairLock(initialState: -1)
        return { sent, total in
            guard total > 0 else { return }
            if sent >= total {
                phase(.transcribing(chunk: chunk, chunks: chunks))
                return
            }
            let percent = Int(sent * 100 / total)
            guard
                lastPercent.withLock({ last in
                    defer { last = max(last, percent) }
                    return percent > last
                })
            else {
                return
            }
            phase(.uploading(sent: sent, total: total, chunk: chunk, chunks: chunks))
        }
    }

    private func setStatus(
        _ state: TranscriptionStatus.State,
        error: TranscriptionFailure? = nil,
        of meeting: Meeting,
        endpoint: Endpoint
    ) async throws {
        let status = TranscriptionStatus(state: state, error: error, engineID: endpoint.engine.id)
        try await store.update(meeting.id) { $0.transcription = status }
    }
}
