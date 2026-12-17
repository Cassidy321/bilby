import AppKit
import BilbyCore
import BilbyStorage
import Foundation
import os

struct TranscriptText: Equatable {
    let passages: [Passage]
    let timing: Timing
    let engine: EngineReference
    let layout: TranscriptLayout

    init(_ transcript: Transcript) {
        passages = Passage.passages(of: transcript)
        timing = transcript.timing
        engine = transcript.engine
        layout = TranscriptLayout(passages)
    }

    static func == (lhs: TranscriptText, rhs: TranscriptText) -> Bool {
        lhs.layout.text === rhs.layout.text
            || (lhs.passages == rhs.passages && lhs.timing == rhs.timing && lhs.engine == rhs.engine)
    }
}

enum ReadingContent: Equatable {
    case loading
    case text(TranscriptText)
    case missing
    case unreadable
    case newer
}

struct Reading: Equatable {
    struct Key: Equatable {
        let id: UUID
        let version: TranscriptionResult?
        let length: TimeInterval?
    }

    let key: Key
    let content: ReadingContent
    var notes: [RecordingNote] = []
}

extension MeetingsModel {
    nonisolated private static let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "reading")

    func reading(of id: UUID) -> ReadingContent? {
        reading?.key.id == id ? reading?.content : nil
    }

    func text(of id: UUID) -> TranscriptText? {
        if case .text(let text) = reading(of: id) { text } else { nil }
    }

    func hasTranscript(_ meeting: Meeting) -> Bool {
        meeting.transcription.result != nil || text(of: meeting.id) != nil
    }

    func read(_ meeting: Meeting) async {
        let key = readingKey(of: meeting)
        if let reading, reading.key == key, reading.content != .loading { return }
        if reading?.key.id != meeting.id { show(Reading(key: key, content: .loading)) }
        await diskWorkDone(for: meeting.id)
        let (content, heard) = await Self.load(meeting.id, from: store)
        let notes = await notes(of: meeting, lasting: key.length, heard: heard)
        guard !Task.isCancelled, reading?.key.id == meeting.id else { return }
        show(Reading(key: key, content: content, notes: notes))
    }

    func readingKey(of meeting: Meeting) -> Reading.Key {
        Reading.Key(id: meeting.id, version: meeting.transcription.result, length: length(of: meeting))
    }

    func notes(of id: UUID) -> [RecordingNote] {
        reading?.key.id == id ? reading?.notes ?? [] : []
    }

    private func notes(
        of meeting: Meeting, lasting length: TimeInterval?, heard: Set<Recording.Track>
    ) async -> [RecordingNote] {
        guard meeting.origin.kind == .recorded, let length,
            let recording = try? await store.recording(for: meeting.id, evenIfDeleted: true)
        else { return [] }
        return RecordingNote.notes(of: recording, lasting: length, heard: heard)
    }

    func copyTranscript(of id: UUID) {
        guard let text = text(of: id) else { return }
        pasteboard.clearContents()
        pasteboard.setString(Passage.plainText(of: text.passages), forType: .string)
        showCopied(id)
        announce(localized("Transcript copied"), .medium)
    }

    func showInFinder(_ id: UUID) {
        Task { [store] in
            let file = await store.fileToShow(for: id)
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    nonisolated private static func load(
        _ id: UUID, from store: MeetingStore
    ) async -> sending (ReadingContent, heard: Set<Recording.Track>) {
        do {
            guard let transcript = try await store.transcript(for: id) else { return (.missing, []) }
            return (.text(TranscriptText(transcript)), transcript.tracks)
        } catch MeetingStoreError.newerFormat {
            return (.newer, [])
        } catch {
            logger.error("Transcript unreadable: \(String(describing: type(of: error)), privacy: .public)")
            return (.unreadable, [])
        }
    }
}
