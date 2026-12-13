import BilbyCore
import Foundation
import os

public struct EngineResponse: Hashable, Sendable {
    public var offset: TimeInterval
    public var body: Data

    public init(offset: TimeInterval, body: Data) {
        self.offset = offset
        self.body = body
    }
}

public enum MeetingStoreError: Error, Equatable {
    case notFound(UUID)
    case newerFormat(UUID)
}

public struct MeetingTrash: Sendable {
    let move: @Sendable (URL) throws -> URL?

    public init(move: @escaping @Sendable (URL) throws -> URL?) {
        self.move = move
    }

    public static let system = MeetingTrash { folder in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &trashed)
        return trashed as URL?
    }
}

public actor MeetingStore {
    public static let meetingFile = "meeting.json"
    public static let audioFile = "audio.m4a"
    public static let transcriptFile = "transcript.json"
    public static let rawTranscriptFile = "transcript.raw.json"
    public static let rawFormatVersion = 1
    public static let defaultRoot = URL.applicationSupportDirectory.appending(
        path: "Bilby/Meetings", directoryHint: .isDirectory)

    public let root: URL
    private let trash: MeetingTrash
    private let fileManager = FileManager.default
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Bilby", category: "storage")

    public init(root: URL = MeetingStore.defaultRoot, trash: MeetingTrash = .system) {
        self.root = root
        self.trash = trash
    }

    public nonisolated func folder(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    public nonisolated func url(of file: String, for id: UUID) -> URL {
        folder(for: id).appending(path: file)
    }

    public nonisolated func audioURL(for id: UUID) -> URL {
        url(of: Self.audioFile, for: id)
    }

    public func create(_ meeting: Meeting) throws {
        try fileManager.createDirectory(at: folder(for: meeting.id), withIntermediateDirectories: true)
        try write(BilbyJSON.encoder().encode(meeting), to: Self.meetingFile, for: meeting.id)
    }

    @discardableResult
    public func update(_ id: UUID, _ change: @Sendable (inout Meeting) -> Void) throws -> Meeting {
        var meeting = try load(id)
        guard !meeting.isReadOnly else { throw MeetingStoreError.newerFormat(id) }
        change(&meeting)
        try write(BilbyJSON.encoder().encode(meeting), to: Self.meetingFile, for: id)
        return meeting
    }

    public func meeting(_ id: UUID) throws -> Meeting {
        try load(id)
    }

    public func meetings() throws -> [Meeting] {
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        let folders = try fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return folders.compactMap(read).sorted(by: Meeting.newestFirst)
    }

    public func saveTranscript(_ transcript: Transcript, responses: [EngineResponse], for id: UUID) throws {
        if let stored = try? Data(contentsOf: url(of: Self.transcriptFile, for: id)),
            Self.formatVersion(of: stored) > Transcript.currentFormatVersion
        {
            throw MeetingStoreError.newerFormat(id)
        }
        try write(Self.rawFile(responses), to: Self.rawTranscriptFile, for: id)
        try write(BilbyJSON.encoder().encode(transcript), to: Self.transcriptFile, for: id)
    }

    public func engineResponses(for id: UUID) throws -> [EngineResponse] {
        let data = try Data(contentsOf: url(of: Self.rawTranscriptFile, for: id))
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entries = file["responses"] as? [[String: Any]]
        else { return [] }
        return try entries.map { entry in
            let body = try JSONSerialization.data(
                withJSONObject: entry["response"] ?? NSNull(), options: .fragmentsAllowed)
            return EngineResponse(offset: entry["offset"] as? TimeInterval ?? 0, body: body)
        }
    }

    static func rawFile(_ responses: [EngineResponse]) -> Data {
        var data = Data("{\n  \"formatVersion\" : \(rawFormatVersion),\n  \"responses\" : [".utf8)
        for (index, response) in responses.enumerated() {
            data += Data("\(index == 0 ? "" : ",")\n    { \"offset\" : \(response.offset), \"response\" : ".utf8)
            data += response.body
            data += Data(" }".utf8)
        }
        data += Data("\n  ]\n}\n".utf8)
        return data
    }

    @discardableResult
    public func resetInterruptedTranscriptions() throws -> [UUID] {
        var reset: [UUID] = []
        let interrupted: Set<TranscriptionStatus.State> = [.queued, .running]
        for meeting in try meetings() where interrupted.contains(meeting.transcription.state) && !meeting.isReadOnly {
            try update(meeting.id) {
                $0.transcription = $0.transcription.replaced(by: TranscriptionStatus(state: .none))
            }
            reset.append(meeting.id)
        }
        return reset
    }

    public func transcript(for id: UUID) throws -> Transcript? {
        do {
            let data = try Data(contentsOf: url(of: Self.transcriptFile, for: id))
            guard Self.formatVersion(of: data) <= Transcript.currentFormatVersion else {
                throw MeetingStoreError.newerFormat(id)
            }
            return try BilbyJSON.decoder().decode(Transcript.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func fileToShow(for id: UUID) -> URL {
        [Self.transcriptFile, Self.audioFile].map { url(of: $0, for: id) }
            .first { fileManager.fileExists(atPath: $0.path) } ?? folder(for: id)
    }

    public func remove(_ id: UUID) throws {
        try fileManager.removeItem(at: folder(for: id))
    }

    public func moveToTrash(_ id: UUID) throws -> URL? {
        let folder = folder(for: id)
        guard fileManager.fileExists(atPath: folder.path) else { throw MeetingStoreError.notFound(id) }
        return try trash.move(folder)
    }

    public func putBack(_ id: UUID, from trashed: URL?) throws -> Meeting {
        let folder = folder(for: id)
        if !fileManager.fileExists(atPath: folder.path) {
            guard let trashed else { throw MeetingStoreError.notFound(id) }
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            try fileManager.moveItem(at: trashed, to: folder)
        }
        return try load(id)
    }

    @discardableResult
    public func discardIncompleteImports() throws -> [UUID] {
        var discarded: [UUID] = []
        for meeting in try meetings() where meeting.origin.kind == .imported && !meeting.isReadOnly {
            let audio = audioURL(for: meeting.id)
            try? fileManager.removeItem(at: AudioTranscoder.partialURL(for: audio))
            if meeting.duration == 0, !fileManager.fileExists(atPath: audio.path) {
                try remove(meeting.id)
                discarded.append(meeting.id)
            }
        }
        return discarded
    }

    private struct Versioned: Decodable {
        let formatVersion: Int
    }

    static func formatVersion(of data: Data) -> Int {
        (try? JSONDecoder().decode(Versioned.self, from: data).formatVersion) ?? 0
    }

    private func load(_ id: UUID) throws -> Meeting {
        do {
            let data = try Data(contentsOf: url(of: Self.meetingFile, for: id))
            return try BilbyJSON.decoder().decode(Meeting.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            throw MeetingStoreError.notFound(id)
        }
    }

    private func read(_ folder: URL) -> Meeting? {
        do {
            let data = try Data(contentsOf: folder.appending(path: Self.meetingFile))
            return try BilbyJSON.decoder().decode(Meeting.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            logger.error("Unreadable meeting in \(folder.lastPathComponent, privacy: .public): \(error)")
            return nil
        }
    }

    private func write(_ data: Data, to file: String, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else { throw MeetingStoreError.notFound(id) }
        try data.write(to: url(of: file, for: id), options: .atomic)
    }
}
