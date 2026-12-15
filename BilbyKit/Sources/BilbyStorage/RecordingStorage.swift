import BilbyCore
import Foundation

extension MeetingStore {
    public static let recordingFile = "recording.json"

    @discardableResult
    public func updateRecording<Result: Sendable>(
        _ id: UUID, _ change: @Sendable (inout Recording) throws -> Result
    ) throws -> Result {
        var recording = try recording(for: id)
        guard !recording.isReadOnly else { throw MeetingStoreError.newerFormat(id) }
        let result = try change(&recording)
        try write(BilbyJSON.encoder().encode(recording), to: Self.recordingFile, for: id)
        return result
    }

    public func recording(for id: UUID) throws -> Recording {
        let data = try contents(of: Self.recordingFile, for: id)
        do {
            return try BilbyJSON.decoder().decode(Recording.self, from: data)
        } catch {
            if Self.formatVersion(of: data) > Recording.currentFormatVersion { throw MeetingStoreError.newerFormat(id) }
            throw error
        }
    }

    public nonisolated func url(of segment: Recording.Segment, for id: UUID) -> URL {
        url(of: segment.file, for: id)
    }

    public nonisolated func url(of track: Recording.Track, for id: UUID) -> URL {
        url(of: "\(track.rawValue).m4a", for: id)
    }

    public nonisolated func segmentBytes(for id: UUID) -> Int64 {
        let files = try? FileManager.default.contentsOfDirectory(
            at: folder(for: id), includingPropertiesForKeys: [.fileSizeKey])
        return (files ?? []).filter { $0.pathExtension == "caf" }.reduce(0) { total, file in
            total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}
