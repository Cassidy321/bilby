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
    let id: UUID
    let version: TranscriptionResult?
    let content: ReadingContent
}

extension MeetingsModel {
    nonisolated private static let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "reading")

    func reading(of id: UUID) -> ReadingContent? {
        reading?.id == id ? reading?.content : nil
    }

    func text(of id: UUID) -> TranscriptText? {
        if case .text(let text) = reading(of: id) { text } else { nil }
    }

    func hasTranscript(_ meeting: Meeting) -> Bool {
        meeting.transcription.result != nil || text(of: meeting.id) != nil
    }

    func read(_ meeting: Meeting) async {
        let version = meeting.transcription.result
        if let reading, reading.id == meeting.id, reading.version == version, reading.content != .loading { return }
        if reading?.id != meeting.id { show(Reading(id: meeting.id, version: version, content: .loading)) }
        await diskWorkDone(for: meeting.id)
        let content = await Self.load(meeting.id, from: store)
        guard !Task.isCancelled, reading?.id == meeting.id else { return }
        show(Reading(id: meeting.id, version: version, content: content))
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

    nonisolated private static func load(_ id: UUID, from store: MeetingStore) async -> sending ReadingContent {
        do {
            guard let transcript = try await store.transcript(for: id) else { return .missing }
            return .text(TranscriptText(transcript))
        } catch MeetingStoreError.newerFormat {
            return .newer
        } catch {
            logger.error("Transcript unreadable: \(String(describing: type(of: error)), privacy: .public)")
            return .unreadable
        }
    }
}
