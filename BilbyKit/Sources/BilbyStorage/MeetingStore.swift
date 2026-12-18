import BilbyCore
import Foundation
import os

public struct EngineResponse: Hashable, Sendable {
    public var offset: TimeInterval
    public var body: Data
    public var track: Recording.Track?
    public var map: TimeMap?

    public init(offset: TimeInterval, body: Data, track: Recording.Track? = nil, map: TimeMap? = nil) {
        self.offset = offset
        self.body = body
        self.track = track
        self.map = map
    }
}

public enum MeetingStoreError: Error, Equatable {
    case notFound(UUID)
    case newerFormat(UUID)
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
    public nonisolated let deletedRoot: URL
    private let fileManager = FileManager.default
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Bilby", category: "storage")

    public init(root: URL = MeetingStore.defaultRoot, deletedRoot: URL? = nil) {
        self.root = root
        self.deletedRoot =
            deletedRoot ?? root.deletingLastPathComponent().appending(path: "Deleted", directoryHint: .isDirectory)
    }

    public nonisolated func folder(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    public nonisolated func deletedFolder(for id: UUID) -> URL {
        deletedRoot.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    public nonisolated func url(of file: String, for id: UUID) -> URL {
        folder(for: id).appending(path: file)
    }

    public nonisolated func audioURL(for id: UUID) -> URL {
        url(of: Self.audioFile, for: id)
    }

    public func create(_ meeting: Meeting, recording: Recording? = nil) throws {
        let folder = folder(for: meeting.id)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            if let recording {
                try write(BilbyJSON.encoder().encode(recording), to: Self.recordingFile, for: meeting.id)
            }
            try write(BilbyJSON.encoder().encode(meeting), to: Self.meetingFile, for: meeting.id)
            try DurableFile.flushToDrive(folder: root)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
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
        try folders(in: root).compactMap(read).map { meeting in
            var kept = meeting
            kept.deletedAt = nil
            return kept
        }
        .sorted(by: Meeting.newestFirst)
    }

    public func recentlyDeleted() throws -> [Meeting] {
        try folders(in: deletedRoot).compactMap { folder in
            guard var meeting = read(folder) else { return nil }
            if meeting.deletedAt == nil { meeting.deletedAt = modificationDate(of: folder) }
            return meeting
        }
        .sorted(by: Meeting.lastDeletedFirst)
    }

    public func saveTranscript(_ transcript: Transcript, responses: [EngineResponse], for id: UUID) throws {
        try refuseNewer(Self.transcriptFile, than: Transcript.currentFormatVersion, for: id)
        let names = try carriedEdits(to: transcript, for: id)
        try write(try Self.rawFile(responses), to: Self.rawTranscriptFile, for: id)
        try write(BilbyJSON.encoder().encode(transcript), to: Self.transcriptFile, for: id)
        guard let names else { return }
        do {
            if names.setsAside { try setEditsAside(of: id) }
            try write(BilbyJSON.encoder().encode(names.edits), to: Self.editsFile, for: id)
        } catch {
            logger.error("Voice names not carried over: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    public func engineResponses(for id: UUID) throws -> [EngineResponse] {
        let data = try Data(contentsOf: url(of: Self.rawTranscriptFile, for: id))
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entries = file["responses"] as? [[String: Any]]
        else { return [] }
        return try entries.map { entry in
            let body = try JSONSerialization.data(
                withJSONObject: entry["response"] ?? NSNull(), options: .fragmentsAllowed)
            let map = try entry["map"].map { try JSONSerialization.data(withJSONObject: $0) }
            return EngineResponse(
                offset: entry["offset"] as? TimeInterval ?? 0, body: body,
                track: (entry["track"] as? String).flatMap(Recording.Track.init),
                map: try map.map { try BilbyJSON.decoder().decode(TimeMap.self, from: $0) })
        }
    }

    static func rawFile(_ responses: [EngineResponse]) throws -> Data {
        var data = Data("{\n  \"formatVersion\" : \(rawFormatVersion),\n  \"responses\" : [".utf8)
        for (index, response) in responses.enumerated() {
            data += Data("\(index == 0 ? "" : ",")\n    { \"offset\" : \(response.offset), ".utf8)
            if let track = response.track { data += Data("\"track\" : \"\(track.rawValue)\", ".utf8) }
            if let map = response.map {
                data += Data("\"map\" : ".utf8) + (try JSONEncoder().encode(map)) + Data(", ".utf8)
            }
            data += Data("\"response\" : ".utf8)
            data += response.body
            data += Data(" }".utf8)
        }
        data += Data("\n  ]\n}\n".utf8)
        return data
    }

    @discardableResult
    public func resetInterruptedTranscriptions() throws -> [UUID] {
        var reset: [UUID] = []
        for meeting in try meetings() where meeting.transcription.isInterrupted && !meeting.isReadOnly {
            try update(meeting.id) {
                $0.transcription = $0.transcription.replaced(by: TranscriptionStatus(state: .none))
            }
            reset.append(meeting.id)
        }
        return reset
    }

    public func transcript(for id: UUID) throws -> Transcript? {
        do {
            let data = try Data(contentsOf: currentFolder(for: id).appending(path: Self.transcriptFile))
            guard Self.formatVersion(of: data) <= Transcript.currentFormatVersion else {
                throw MeetingStoreError.newerFormat(id)
            }
            return try BilbyJSON.decoder().decode(Transcript.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func fileToShow(for id: UUID) -> URL {
        let folder = currentFolder(for: id)
        return [Self.transcriptFile, Self.audioFile].map { folder.appending(path: $0) }
            .first { fileManager.fileExists(atPath: $0.path) } ?? folder
    }

    public func audioToPlay(for id: UUID) -> URL? {
        let audio = currentFolder(for: id).appending(path: Self.audioFile)
        return fileManager.fileExists(atPath: audio.path) ? audio : nil
    }

    public func remove(_ id: UUID) throws {
        try fileManager.removeItem(at: folder(for: id))
    }

    public func moveToTrash(_ id: UUID, at date: Date) throws {
        let folder = folder(for: id)
        let meeting = try load(id)
        if meeting.isReadOnly {
            try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
        } else {
            try update(id) { meeting in
                meeting.deletedAt = date
                if meeting.transcription.isInterrupted {
                    meeting.transcription = meeting.transcription.replaced(by: TranscriptionStatus(state: .none))
                }
            }
        }
        do {
            try fileManager.createDirectory(at: deletedRoot, withIntermediateDirectories: true)
            try fileManager.moveItem(at: folder, to: deletedFolder(for: id))
        } catch {
            if !meeting.isReadOnly { try? update(id) { $0.deletedAt = nil } }
            throw error
        }
    }

    public func putBack(_ id: UUID) throws -> Meeting {
        let deleted = deletedFolder(for: id)
        if fileManager.fileExists(atPath: deleted.path) {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            try fileManager.moveItem(at: deleted, to: folder(for: id))
        }
        let meeting = try load(id)
        guard !meeting.isReadOnly, meeting.isDeleted else { return meeting }
        return try update(id) { $0.deletedAt = nil }
    }

    public func erase(_ id: UUID) throws {
        let deleted = deletedFolder(for: id)
        guard fileManager.fileExists(atPath: deleted.path) else { return }
        try fileManager.removeItem(at: deleted)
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
        try BilbyJSON.decoder().decode(Meeting.self, from: contents(of: Self.meetingFile, in: folder(for: id), for: id))
    }

    func contents(of file: String, in folder: URL, for id: UUID) throws -> Data {
        do {
            return try Data(contentsOf: folder.appending(path: file))
        } catch CocoaError.fileReadNoSuchFile {
            throw MeetingStoreError.notFound(id)
        }
    }

    func refuseNewer(_ file: String, than version: Int, for id: UUID) throws {
        if let stored = try? Data(contentsOf: url(of: file, for: id)), Self.formatVersion(of: stored) > version {
            throw MeetingStoreError.newerFormat(id)
        }
    }

    private func folders(in parent: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: parent.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    }

    func currentFolder(for id: UUID) -> URL {
        let folder = folder(for: id)
        return fileManager.fileExists(atPath: folder.path) ? folder : deletedFolder(for: id)
    }

    private func modificationDate(of folder: URL) -> Date {
        (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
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

    func write(_ data: Data, to file: String, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else { throw MeetingStoreError.notFound(id) }
        try DurableFile.replace(url(of: file, for: id), with: data)
    }
}
