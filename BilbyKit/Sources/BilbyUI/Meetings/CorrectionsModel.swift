import BilbyCore
import BilbyStorage
import Foundation

extension MeetingsModel {
    func canCorrect(_ id: UUID) -> Bool {
        guard let meeting = meeting(id), !meeting.isReadOnly, jobs[id] == nil, showsLatestText(of: meeting),
            let text = text(of: id), text.timing != .none
        else { return false }
        return voiceEditing(of: id)?.state.isWritable == true
    }

    func hasCorrections(_ id: UUID) -> Bool {
        if let edits = unsavedEdits[id] ?? voiceEditing(of: id)?.edits { return edits.hasCorrections }
        guard case .edits(let written)? = writtenEdits[id] else { return false }
        return written.hasCorrections
    }

    func correct(_ place: Int, of id: UUID, to typed: String, madeOn transcript: Date? = nil) {
        guard let pair = corrected(place, of: id, to: typed, madeOn: transcript) else { return }
        let (current, edits) = pair
        let removes = Correction.cleaned(typed).isEmpty
        change(
            id, from: current, to: edits, undoName: localized("Correction"),
            announcing: removes ? localized("Passage removed. Command Z to undo") : localized("Passage corrected"),
            undone: localized("Undone: correction"), redone: localized("Redone: correction"))
    }

    func abandon(_ place: Int, of id: UUID, typed: String, madeOn transcript: Date? = nil) {
        guard let pair = corrected(place, of: id, to: typed, madeOn: transcript), let undoManager else { return }
        let (current, edits) = pair
        let name = localized("Correction")
        registerUndo(name, for: id, ofEdits: true) { model in
            model.registerUndo(name, for: id, ofEdits: true) { model in
                model.step(name, of: id) { model in
                    model.change(
                        id, from: current, to: edits, undoName: name, announcing: localized("Redone: correction"),
                        undone: localized("Undone: correction"), redone: localized("Redone: correction"))
                }
            }
        }
        undoManager.undo()
    }

    func restore(_ place: Int, of id: UUID) {
        restoring(
            place, of: id, undoName: localized("Put Back"), undone: localized("Undone: passage put back"),
            redone: localized("Redone: passage put back"))
    }

    func restoreEngineText(_ place: Int, of id: UUID, madeOn transcript: Date? = nil) {
        restoring(
            place, of: id, undoName: localized("Engine’s Text"), undone: localized("Undone: engine’s text"),
            redone: localized("Redone: engine’s text"), madeOn: transcript)
    }

    private func restoring(
        _ place: Int, of id: UUID, undoName: String, undone: String, redone: String, madeOn transcript: Date? = nil
    ) {
        guard canCorrect(id), let current = voiceEditing(of: id)?.edits, let text = text(of: id),
            transcript.map({ $0 == text.transcript.createdAt }) != false,
            text.layout.passages.indices.contains(place)
        else { return }
        let texts = Correction.restored(
            text.layout.passages[place], lines: text.lines, engine: text.transcript.segments)
        let edits = texts.reduce(current) { $0.correcting($1.key, to: $1.value) }
        guard edits != current else { return }
        change(
            id, from: current, to: edits, undoName: undoName, announcing: localized("Engine’s text restored"),
            undone: undone, redone: redone)
    }

    private func corrected(_ place: Int, of id: UUID, to typed: String, madeOn transcript: Date?) -> (Edits, Edits)? {
        guard canCorrect(id), let current = voiceEditing(of: id)?.edits, let text = text(of: id),
            transcript.map({ $0 == text.transcript.createdAt }) != false,
            text.layout.passages.indices.contains(place), !text.layout.passages[place].isRemoved
        else { return nil }
        let passage = text.layout.passages[place]
        let pieces = Correction.pieceTexts(of: passage, typed: typed)
        let segments = Correction.segmentTexts(pieces, of: passage, lines: text.lines)
        let edits = segments.reduce(current) { $0.correcting($1.key, to: $1.value) }
        return edits == current ? nil : (current, edits)
    }
}
