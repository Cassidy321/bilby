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

    init(_ transcript: Transcript, missing: [SoundGap] = []) {
        passages = Passage.passages(of: transcript)
        timing = transcript.timing
        engine = transcript.engine
        layout = TranscriptLayout(passages, missing: missing)
    }

    func passage(at time: TimeInterval) -> Passage? {
        passages.last { passage in
            guard let start = passage.start else { return false }
            return start...max(start, passage.end ?? start) ~= time
        }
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
    var gaps = RecordingGaps()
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
        let recording = await recording(of: meeting)
        let gaps = recording.flatMap { recording in key.length.map { RecordingGaps(in: recording, lasting: $0) } }
        let (content, heard) = await Self.load(meeting.id, missing: gaps?.named ?? [], from: store)
        guard !Task.isCancelled, reading?.key.id == meeting.id else { return }
        var reading = Reading(key: key, content: content)
        if let recording, let gaps, let length = key.length {
            reading.gaps = gaps
            reading.notes = RecordingNote.notes(of: recording, lasting: length, missing: gaps, heard: heard)
        }
        show(reading)
    }

    func readingKey(of meeting: Meeting) -> Reading.Key {
        Reading.Key(id: meeting.id, version: meeting.transcription.result, length: length(of: meeting))
    }

    func notes(of id: UUID) -> [RecordingNote] {
        reading?.key.id == id ? reading?.notes ?? [] : []
    }

    func gaps(of id: UUID) -> RecordingGaps {
        reading?.key.id == id ? reading?.gaps ?? RecordingGaps() : RecordingGaps()
    }

    private func recording(of meeting: Meeting) async -> Recording? {
        guard meeting.origin.kind == .recorded else { return nil }
        return try? await store.recording(for: meeting.id, evenIfDeleted: true)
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
        _ id: UUID, missing: [SoundGap], from store: MeetingStore
    ) async -> sending (ReadingContent, heard: Set<Recording.Track>) {
        do {
            guard let transcript = try await store.transcript(for: id) else { return (.missing, []) }
            return (.text(TranscriptText(transcript, missing: missing)), transcript.tracks)
        } catch MeetingStoreError.newerFormat {
            return (.newer, [])
        } catch {
            logger.error("Transcript unreadable: \(String(describing: type(of: error)), privacy: .public)")
            return (.unreadable, [])
        }
    }
}
