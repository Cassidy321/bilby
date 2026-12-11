import BilbyCore
import Foundation

public struct MeetingImporter: Sendable {
    public let store: MeetingStore

    public init(store: MeetingStore) {
        self.store = store
    }

    public func makeMeeting(for file: URL, at date: Date = Date()) async throws -> Meeting {
        let meeting = Meeting(
            title: MeetingTitle.fromFileName(file.lastPathComponent),
            createdAt: date,
            origin: .imported(file.lastPathComponent),
            transcription: TranscriptionStatus(state: .queued)
        )
        try await store.create(meeting)
        return meeting
    }

    public func importAudio(
        from file: URL,
        into meeting: Meeting,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Meeting {
        let accessing = file.startAccessingSecurityScopedResource()
        defer {
            if accessing { file.stopAccessingSecurityScopedResource() }
        }
        do {
            let duration = try await AudioTranscoder.transcode(
                file, to: store.audioURL(for: meeting.id), format: .playback, progress: progress)
            return try await store.update(meeting.id) { $0.duration = duration }
        } catch {
            try? await store.remove(meeting.id)
            throw error
        }
    }
}
