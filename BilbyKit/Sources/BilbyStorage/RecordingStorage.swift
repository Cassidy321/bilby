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

    public func recording(for id: UUID, evenIfDeleted: Bool = false) throws -> Recording {
        let folder = evenIfDeleted ? currentFolder(for: id) : folder(for: id)
        let data = try contents(of: Self.recordingFile, in: folder, for: id)
        do {
            return try BilbyJSON.decoder().decode(Recording.self, from: data)
        } catch {
            if Self.formatVersion(of: data) > Recording.currentFormatVersion { throw MeetingStoreError.newerFormat(id) }
            throw error
        }
    }

    public func unfinishedRecordings(among meetings: [Meeting]) -> [Meeting] {
        meetings.filter { meeting in
            guard meeting.origin.kind == .recorded, !meeting.isReadOnly else { return false }
            let segments = segmentFiles(for: meeting.id)
            return meeting.needsAssembly
                ? meeting.awaitsAssembly || segments.contains { size(of: $0) > TrackSegment.headerSize }
                : !segments.isEmpty
        }
    }

    public nonisolated func url(of segment: Recording.Segment, for id: UUID) -> URL {
        url(of: segment.file, for: id)
    }

    public nonisolated func url(of track: Recording.Track, for id: UUID) -> URL {
        url(of: "\(track.rawValue).m4a", for: id)
    }

    public nonisolated func segmentBytes(for id: UUID) -> Int64 {
        segmentFiles(for: id).reduce(0) { $0 + Int64(size(of: $1)) }
    }

    private nonisolated func size(of file: URL) -> Int {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    private nonisolated func segmentFiles(for id: UUID) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(
            at: folder(for: id), includingPropertiesForKeys: [.fileSizeKey])
        return (files ?? []).filter { $0.pathExtension == "caf" }
    }
}
