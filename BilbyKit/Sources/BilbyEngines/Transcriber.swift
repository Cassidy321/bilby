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

public struct TrackUpload: Hashable, Sendable {
    public let track: Recording.Track
    public let plan: UploadPlan
    public fileprivate(set) var chunk = 1
    public fileprivate(set) var sent: Int64 = 0
    public fileprivate(set) var isSending = true
    public fileprivate(set) var isReceived = false

    public init(track: Recording.Track, plan: UploadPlan) {
        self.track = track
        self.plan = plan
    }

    fileprivate init(received answer: TrackAnswer) {
        self.init(track: answer.track, plan: answer.plan)
        chunk = plan.chunks
        isReceived = true
        chunkSent()
    }

    fileprivate mutating func chunkSent() {
        sent = plan.sent(chunk: chunk, share: 1)
        isSending = false
    }
}

public enum TranscriptionPhase: Hashable, Sendable {
    case preparing(Double)
    case uploading(sent: Int64, chunk: Int, plan: UploadPlan)
    case transcribing(chunk: Int, plan: UploadPlan)
    case preparingCall(Double)
    case uploadingCall([TrackUpload])
    case transcribingCall([TrackUpload])
    case saving
    case answered(timing: Timing, speakers: Bool)
}

public enum TranscriberError: Error, Equatable {
    case alreadyRunning(UUID)
    case audioMissing(UUID)
    case nothingSaid(UUID)
}

private struct MissingTimes: Error {
    let speakers: Bool
}

extension TranscriptionFailure {
    public init(_ error: any Error) {
        self =
            switch error {
            case let error as EngineError: error.failure
            case TranscriberError.alreadyRunning: .alreadyRunning
            case TranscriberError.nothingSaid: .noSpeech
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
    private enum State {
        case running
        case cancelled
        case saving
    }

    private let states = OSAllocatedUnfairLock(initialState: [UUID: State]())

    func start(_ id: UUID) -> Bool {
        states.withLock { states in
            guard states[id] == nil else { return false }
            states[id] = .running
            return true
        }
    }

    func save(_ id: UUID) -> Bool {
        states.withLock { states in
            guard states[id] == .running else { return false }
            states[id] = .saving
            return true
        }
    }

    func cancel(_ id: UUID) -> Bool {
        states.withLock { states in
            guard states[id] != .saving else { return false }
            if states[id] != nil { states[id] = .cancelled }
            return true
        }
    }

    func finish(_ id: UUID) {
        states.withLock { _ = $0.removeValue(forKey: id) }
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

private final class CallProgress: Sendable {
    private let uploads: OSAllocatedUnfairLock<[TrackUpload]>
    private let report: @Sendable (TranscriptionPhase) -> Void

    init(_ uploads: [TrackUpload], report: @escaping @Sendable (TranscriptionPhase) -> Void) {
        self.uploads = OSAllocatedUnfairLock(initialState: uploads)
        self.report = report
        report(.uploadingCall(uploads))
    }

    func show(_ phase: TranscriptionPhase, of track: Recording.Track) {
        change(track) { upload in
            switch phase {
            case .uploading(let sent, let chunk, _):
                upload.chunk = chunk
                upload.sent = sent
                upload.isSending = true
            case .transcribing: upload.chunkSent()
            default: break
            }
        }
    }

    func answered(_ track: Recording.Track) {
        change(track) { $0.chunkSent() }
    }

    func stopped(_ track: Recording.Track) {
        change(track) { $0.isSending = false }
    }

    private func change(_ track: Recording.Track, _ change: @Sendable (inout TrackUpload) -> Void) {
        uploads.withLock { uploads in
            guard let index = uploads.firstIndex(where: { $0.track == track }) else { return }
            let before = uploads[index]
            change(&uploads[index])
            guard uploads[index] != before else { return }
            report(uploads.contains(where: \.isSending) ? .uploadingCall(uploads) : .transcribingCall(uploads))
        }
    }
}

private struct Answer {
    let segments: [Segment]
    let timing: Timing
    let language: String?
    let countsVoices: Bool
    let responses: [EngineResponse]
    let elapsed: TimeInterval
}

public struct Transcriber: Sendable {
    public let store: MeetingStore
    public let client: EngineClient
    public let workFolder: URL
    public let convert: AudioConversion
    public let prepareCall: CallPreparation
    private let running = RunningTranscriptions()
    private let received = ReceivedAnswers()

    public init(
        store: MeetingStore, client: EngineClient = EngineClient(), workFolder: URL? = nil,
        convert: @escaping AudioConversion = AudioTranscoder.transcode,
        prepareCall: @escaping CallPreparation = CallUploads.prepare
    ) {
        self.store = store
        self.client = client
        self.convert = convert
        self.prepareCall = prepareCall
        self.workFolder =
            workFolder
            ?? FileManager.default.temporaryDirectory.appending(path: "bilby-upload", directoryHint: .isDirectory)
    }

    public func hasAnswers(for id: UUID) -> Bool {
        received.hasAnswers(for: id)
    }

    public func forgetAnswers(for id: UUID) {
        received.forget(id)
    }

    public func cancel(_ id: UUID) -> Bool {
        running.cancel(id)
    }

    public func removeLeftovers() async {
        try? FileManager.default.removeItem(at: workFolder)
    }

    public func transcribe(
        _ meeting: Meeting,
        with endpoint: Endpoint,
        lacksTimes: Bool = false,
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
            let answer =
                meeting.origin.kind == .recorded && !lacksTimes
                ? try await transcribeCall(meeting, with: endpoint, in: folder, phase: phase)
                : try await transcribeWhole(meeting, with: endpoint, in: folder, phase: phase)
            try Task.checkCancellation()
            guard running.save(meeting.id) else { throw CancellationError() }
            phase(.saving)
            let transcript = Transcript(
                createdAt: Date(),
                engine: EngineReference(
                    name: endpoint.engine.name, baseURL: endpoint.account.baseURL, model: endpoint.engine.model),
                language: answer.language,
                timing: answer.timing,
                segments: answer.segments
            )
            try await store.saveTranscript(transcript, responses: answer.responses, for: meeting.id)
            received.forget(meeting.id)
            phase(.answered(timing: answer.timing, speakers: answer.segments.contains { $0.speaker != nil }))
            let result = TranscriptionResult(
                engine: transcript.engine, timing: transcript.timing,
                voices: answer.countsVoices ? transcript.voices : nil, finishedAt: transcript.createdAt,
                elapsed: answer.elapsed)
            return try await save(TranscriptionStatus(state: .done, engineID: engineID, result: result), of: meeting)
        } catch {
            guard error is CancellationError || Task.isCancelled else {
                _ = try? await save(.failed(error, engineID: engineID), of: meeting)
                throw error
            }
            received.forget(meeting.id)
            _ = try? await save(TranscriptionStatus(state: .none, engineID: engineID), of: meeting)
            throw CancellationError()
        }
    }

    private func transcribeWhole(
        _ meeting: Meeting, with endpoint: Endpoint, in folder: URL,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) async throws -> Answer {
        let isCall = meeting.origin.kind == .recorded
        let (chunks, plan) = try await prepare(meeting, limit: endpoint.engine.uploadLimit, in: folder, phase: phase)
        let (answers, elapsed) = try await send(
            chunks.map(\.file), plan: plan, with: endpoint, in: folder, acceptsSilence: isCall, phase: phase)
        guard !isCall || !answers.allSatisfy(\.response.isBlank) else {
            throw TranscriberError.nothingSaid(meeting.id)
        }
        let merged = ChunkPlanner.merge(zip(chunks, answers).map { ($0.offset, $1.response) })
        return Answer(
            segments: merged.segments,
            timing: isCall ? CallTranscript.timing(of: answers.map(\.response)) : merged.timing,
            language: merged.language, countsVoices: chunks.count == 1,
            responses: zip(chunks, answers).map { EngineResponse(offset: $0.offset, body: $1.body) }, elapsed: elapsed)
    }

    private func transcribeCall(
        _ meeting: Meeting, with endpoint: Endpoint, in folder: URL,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) async throws -> Answer {
        let isRetry = received.hasAnswers(for: meeting.id)
        let uploads = try await prepareCall(meeting.id, store, endpoint.engine.uploadLimit, folder) {
            phase(isRetry ? .preparing($0) : .preparingCall($0))
        }
        guard !uploads.isEmpty else { throw TranscriberError.nothingSaid(meeting.id) }
        do {
            let answers = try await send(uploads, of: meeting.id, with: endpoint, in: folder, phase: phase)
            guard !answers.flatMap(\.parts).allSatisfy(\.response.isBlank) else {
                received.forget(meeting.id)
                throw TranscriberError.nothingSaid(meeting.id)
            }
            let merged = CallTranscript.merge(answers)
            let callChunks = answers.first { $0.track == .system }?.parts.count ?? 0
            return Answer(
                segments: merged.segments, timing: merged.timing, language: merged.language,
                countsVoices: callChunks < 2 || !merged.segments.contains { $0.track == .system && $0.speaker != nil },
                responses: answers.flatMap { answer in
                    answer.parts.map {
                        EngineResponse(offset: $0.range.lowerBound, body: $0.body, track: answer.track, map: answer.map)
                    }
                },
                elapsed: answers.map(\.elapsed).max() ?? 0)
        } catch let error as MissingTimes {
            received.forget(meeting.id)
            phase(.answered(timing: .none, speakers: error.speakers))
            return try await transcribeWhole(meeting, with: endpoint, in: folder, phase: phase)
        }
    }

    private func send(
        _ uploads: [CallUpload], of id: UUID, with endpoint: Endpoint, in folder: URL,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void
    ) async throws -> [TrackAnswer] {
        let request = EngineRequest(endpoint)
        var answers = received.answers(for: id, to: request)
        let tracks = try uploads.map { upload in
            try answers[upload.track].map(TrackUpload.init(received:))
                ?? TrackUpload(
                    track: upload.track, plan: UploadPlan(sizes: try upload.chunks.map { try size(of: $0.file) }))
        }
        let progress = CallProgress(tracks, report: phase)
        var failures: [Recording.Track: any Error] = [:]
        try await withThrowingTaskGroup(of: (Recording.Track, Result<TrackAnswer, any Error>).self) { group in
            for (upload, track) in zip(uploads, tracks) where answers[upload.track] == nil {
                group.addTask {
                    do {
                        let answer = try await send(
                            upload, plan: track.plan, with: endpoint, in: folder, progress: progress)
                        return (upload.track, .success(answer))
                    } catch let error where !(error is MissingTimes || error is CancellationError) {
                        progress.stopped(upload.track)
                        return (upload.track, .failure(error))
                    }
                }
            }
            for try await (track, result) in group {
                switch result {
                case .success(let answer):
                    answers[track] = answer
                    received.keep(answer, for: id, to: request)
                case .failure(let error): failures[track] = error
                }
            }
        }
        if let failure = Self.mostUseful(uploads.compactMap { failures[$0.track] }) { throw failure }
        return uploads.compactMap { answers[$0.track] }
    }

    private static func mostUseful(_ failures: [any Error]) -> (any Error)? {
        failures.first { [.unauthorized, .tooLarge].contains(TranscriptionFailure($0)) } ?? failures.first
    }

    private func send(
        _ upload: CallUpload, plan: UploadPlan, with endpoint: Endpoint, in folder: URL, progress: CallProgress
    ) async throws -> TrackAnswer {
        let (answers, elapsed) = try await send(
            upload.chunks.map(\.file), plan: plan, with: endpoint, in: folder, acceptsSilence: true
        ) {
            progress.show($0, of: upload.track)
        } check: { response in
            progress.answered(upload.track)
            guard response.hasTimedPassages || !response.words.isEmpty || response.isBlank else {
                throw MissingTimes(speakers: response.segments.contains { $0.speaker != nil })
            }
        }
        let parts = zip(upload.chunks, answers).map {
            TrackAnswer.Part(range: $0.range, response: $1.response, body: $1.body)
        }
        return TrackAnswer(track: upload.track, map: upload.map, parts: parts, plan: plan, elapsed: elapsed)
    }

    private func send(
        _ files: [URL], plan: UploadPlan, with endpoint: Endpoint, in folder: URL, acceptsSilence: Bool,
        phase: @escaping @Sendable (TranscriptionPhase) -> Void,
        check: (TranscriptionResponse) throws -> Void = { _ in }
    ) async throws -> (answers: [(response: TranscriptionResponse, body: Data)], elapsed: TimeInterval) {
        var answers: [(response: TranscriptionResponse, body: Data)] = []
        var elapsed: TimeInterval = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let wait = WaitClock()
            let answer = try await client.transcribe(
                file: file, with: endpoint, workFolder: folder, acceptsSilence: acceptsSilence,
                onUpload: Self.uploadReporter(chunk: index + 1, plan: plan, wait: wait, phase: phase))
            elapsed += wait.elapsed
            try check(answer.response)
            answers.append(answer)
        }
        return (answers, elapsed)
    }

    private func size(of file: URL) throws -> Int64 {
        Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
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
            plan.sizes.append(try size(of: file))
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
