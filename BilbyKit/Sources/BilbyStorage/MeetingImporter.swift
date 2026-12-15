import AVFoundation
import BilbyCore
import Foundation

public enum ImportFailure: Hashable, Sendable {
    case noSound
    case unreadable
    case notSaved

    public init(_ error: any Error) {
        self =
            switch error {
            case AudioTranscoderError.noAudioTrack: .noSound
            case AudioTranscoderError.unwritable, AVError.diskFull, CocoaError.fileWriteOutOfSpace,
                CocoaError.fileWriteNoPermission, CocoaError.fileWriteVolumeReadOnly, CocoaError.fileWriteUnknown,
                POSIXError.ENOSPC, is MeetingStoreError:
                .notSaved
            default: .unreadable
            }
    }
}

public struct MeetingImporter: Sendable {
    public let store: MeetingStore
    private let convert: AudioConversion

    public init(store: MeetingStore, convert: @escaping AudioConversion = AudioTranscoder.transcode) {
        self.store = store
        self.convert = convert
    }

    public static func meeting(for file: URL, at date: Date = Date()) -> Meeting {
        Meeting(
            title: MeetingTitle.fromFileName(file.lastPathComponent),
            createdAt: date,
            origin: .imported(file.lastPathComponent))
    }

    public func importAudio(
        from file: URL,
        into meeting: Meeting,
        measured: @Sendable (Meeting) -> Void = { _ in },
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Meeting {
        let accessing = file.startAccessingSecurityScopedResource()
        defer {
            if accessing { file.stopAccessingSecurityScopedResource() }
        }
        do {
            try await store.create(meeting)
            var known = meeting
            known.duration = try await AudioTranscoder.duration(of: file)
            known.origin.fileSize = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
            measured(known)
            known.duration = try await convert(file, store.audioURL(for: meeting.id), .playback, nil, progress)
            let imported = known
            let saved = try await store.update(meeting.id) {
                $0.duration = imported.duration
                $0.origin = imported.origin
            }
            try Task.checkCancellation()
            return saved
        } catch {
            try? await store.remove(meeting.id)
            throw Task.isCancelled ? CancellationError() : error
        }
    }
}
