import BilbyCore
import Foundation
import os

public enum MeetingStoreError: Error, Equatable {
    case notFound(UUID)
    case newerFormat(UUID)
}

public actor MeetingStore {
    public static let meetingFile = "meeting.json"
    public static let audioFile = "audio.m4a"
    public static let transcriptFile = "transcript.json"
    public static let rawTranscriptFile = "transcript.raw.json"
    public static let defaultRoot = URL.applicationSupportDirectory.appending(
        path: "Bilby/Meetings", directoryHint: .isDirectory)

    public let root: URL
    private let fileManager = FileManager.default
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Bilby", category: "storage")

    public init(root: URL = MeetingStore.defaultRoot) {
        self.root = root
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

    public func meetings() throws -> [Meeting] {
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        let folders = try fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return folders.compactMap(read).sorted { $0.createdAt > $1.createdAt }
    }

    public func saveTranscript(_ transcript: Transcript, raw: Data, for id: UUID) throws {
        try write(raw, to: Self.rawTranscriptFile, for: id)
        try write(BilbyJSON.encoder().encode(transcript), to: Self.transcriptFile, for: id)
    }

    public func transcript(for id: UUID) throws -> Transcript? {
        do {
            let data = try Data(contentsOf: url(of: Self.transcriptFile, for: id))
            return try BilbyJSON.decoder().decode(Transcript.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func remove(_ id: UUID) throws {
        try fileManager.removeItem(at: folder(for: id))
    }

    public func discardIncompleteImports() throws -> [UUID] {
        var discarded: [UUID] = []
        for meeting in try meetings() where meeting.origin.kind == .imported {
            let audio = audioURL(for: meeting.id)
            try? fileManager.removeItem(at: AudioTranscoder.partialURL(for: audio))
            if !fileManager.fileExists(atPath: audio.path) {
                try remove(meeting.id)
                discarded.append(meeting.id)
            }
        }
        return discarded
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
