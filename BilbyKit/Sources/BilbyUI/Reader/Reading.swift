import AppKit
import BilbyCore
import BilbyStorage
import Foundation
import os

struct TranscriptText: Equatable {
    let transcript: Transcript
    let missing: [SoundGap]
    let corrections: [Int: String]
    private let structure: [Passage]
    let passages: [Passage]
    let timing: Timing
    let engine: EngineReference
    let labels: [Voice: VoiceLabel]
    private let engineLabels: [Voice: VoiceLabel]
    private(set) var layout: TranscriptLayout

    var names: VoiceNames { layout.names }

    var lines: CorrectedLines { CorrectedLines(transcript, corrections: corrections) }

    init(_ transcript: Transcript, missing: [SoundGap] = [], edits: Edits? = nil) {
        self.init(
            transcript, missing: missing, edits: edits, structure: Passage.structure(of: transcript),
            labels: Passage.labels(of: transcript))
    }

    private init(
        _ transcript: Transcript, missing: [SoundGap], edits: Edits?, structure: [Passage],
        labels: [Voice: VoiceLabel]
    ) {
        self.transcript = transcript
        self.missing = missing
        self.structure = structure
        corrections = transcript.timing == .none ? [:] : edits?.corrections ?? [:]
        engineLabels = labels
        let labels =
            transcript.timing == .none || edits == nil
            ? labels : Passage.labels(labels, adding: edits?.addedLabels ?? [])
        let voices = Dictionary(labels.map { ($1, $0) }) { first, _ in first }
        let given = (edits?.givenVoices ?? [:]).compactMapValues { voices[$0] }
        passages = Passage.applying(corrections, given: given, to: structure, of: transcript)
        timing = transcript.timing
        engine = transcript.engine
        self.labels = labels
        let names = edits.map { VoiceNames($0, labels: labels) } ?? VoiceNames()
        layout = TranscriptLayout(passages, missing: missing, names: names)
    }

    func renamed(_ names: VoiceNames) -> TranscriptText {
        var text = self
        text.layout = layout.renamed(names)
        return text
    }

    func labels(for edits: Edits) -> [Voice: VoiceLabel] {
        timing == .none ? engineLabels : Passage.labels(engineLabels, adding: edits.addedLabels)
    }

    func corrected(_ edits: Edits) -> TranscriptText {
        TranscriptText(transcript, missing: missing, edits: edits, structure: structure, labels: engineLabels)
    }

    func engineText(of place: Int) -> String? {
        structure.indices.contains(place) ? structure[place].text : nil
    }

    func voiceName(at time: TimeInterval) -> String? {
        passage(at: time)?.voiceName(names)
    }

    func longestPassage(of voice: Voice) -> ClosedRange<TimeInterval>? {
        let root = names.root(of: voice)
        return passages.filter { !$0.isRemoved && $0.voice.map(names.root) == root }
            .compactMap { passage in passage.start.map { $0...max($0, passage.end ?? $0) } }
            .max { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }
    }

    func passage(at time: TimeInterval) -> Passage? {
        passages.last { passage in
            guard !passage.isRemoved, let start = passage.start else { return false }
            return start...max(start, passage.end ?? start) ~= time
        }
    }

    static func == (lhs: TranscriptText, rhs: TranscriptText) -> Bool {
        lhs.layout.text === rhs.layout.text
            || (lhs.passages == rhs.passages && lhs.timing == rhs.timing && lhs.engine == rhs.engine
                && lhs.names == rhs.names)
    }
}

enum ReadingContent: Equatable {
    case loading
    case text(TranscriptText)
    case missing
    case unreadable
    case newer
}

enum EditsState: Equatable {
    case writable
    case setAside
    case unreadable
    case newer

    var isWritable: Bool { self == .writable || self == .setAside }
}

struct VoiceEditing: Equatable {
    var edits: Edits
    var state: EditsState
}

struct Reading: Equatable {
    struct Key: Equatable {
        let id: UUID
        let version: TranscriptionResult?
        let length: TimeInterval?
    }

    let key: Key
    var content: ReadingContent
    var notes: [RecordingNote] = []
    var gaps = RecordingGaps()
    var voices: VoiceEditing?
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
        let (content, heard, voices) = await Self.load(
            meeting.id, missing: gaps?.named ?? [], unsaved: unsavedEdits[meeting.id], from: store)
        guard !Task.isCancelled, reading?.key.id == meeting.id else { return }
        if voices?.state == .setAside { setsNamesAside.insert(meeting.id) }
        if let voices, unsavedEdits[meeting.id] == nil { writtenEdits[meeting.id] = Self.written(voices) }
        var reading = Reading(key: key, content: content, voices: voices)
        if let recording, let gaps, let length = key.length {
            reading.gaps = gaps
            reading.notes = RecordingNote.notes(of: recording, lasting: length, missing: gaps, heard: heard)
        }
        show(reading)
        guard let change = announcedOnReading else { return }
        announcedOnReading = nil
        guard change.id == meeting.id else { return }
        if case .text(let text) = content {
            announceChange(
                from: VoiceNames(change.previous, labels: text.labels), in: text, announcing: change.announcing)
        } else if let announcing = change.announcing {
            announce(announcing, .medium)
        }
    }

    func readingKey(of meeting: Meeting) -> Reading.Key {
        var version = meeting.transcription.result
        version?.voices = nil
        return Reading.Key(id: meeting.id, version: version, length: length(of: meeting))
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
        finishTyping()
        guard let text = text(of: id) else { return }
        pasteboard.clearContents()
        pasteboard.setString(Passage.plainText(of: text.layout.passages, names: text.names), forType: .string)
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
        _ id: UUID, missing: [SoundGap], unsaved: Edits?, from store: MeetingStore
    ) async -> sending (ReadingContent, heard: Set<Recording.Track>, voices: VoiceEditing?) {
        do {
            guard let transcript = try await store.transcript(for: id) else { return (.missing, [], nil) }
            let voices = voices(
                of: transcript, stored: await store.edits(for: id, fitting: transcript), unsaved: unsaved)
            let text = TranscriptText(transcript, missing: missing, edits: voices.edits)
            return (.text(text), transcript.tracks, voices)
        } catch MeetingStoreError.newerFormat {
            return (.newer, [], nil)
        } catch {
            logger.error("Transcript unreadable: \(String(describing: type(of: error)), privacy: .public)")
            return (.unreadable, [], nil)
        }
    }

    nonisolated static func written(_ voices: VoiceEditing) -> StoredEdits {
        switch voices.state {
        case .writable: .edits(voices.edits)
        case .setAside: .doesNotFit
        case .unreadable: .unreadable
        case .newer: .newer
        }
    }

    nonisolated static func voices(of transcript: Transcript, stored: StoredEdits, unsaved: Edits?) -> VoiceEditing {
        let blank = Edits(transcriptCreatedAt: transcript.createdAt)
        var voices =
            switch stored {
            case .absent: VoiceEditing(edits: blank, state: .writable)
            case .edits(let edits): VoiceEditing(edits: edits, state: .writable)
            case .doesNotFit: VoiceEditing(edits: blank, state: .setAside)
            case .unreadable: VoiceEditing(edits: blank, state: .unreadable)
            case .newer: VoiceEditing(edits: blank, state: .newer)
            }
        if let unsaved, voices.state.isWritable, unsaved.fits(transcript) { voices.edits = unsaved }
        return voices
    }
}
