import AppKit
import BilbyCore
import BilbyEngines
import BilbyStorage
import Foundation
import os

struct SuggestedName: Hashable {
    let name: String
    let isHere: Bool
}

struct ChangeToAnnounce {
    let id: UUID
    let previous: Edits
    let announcing: String?
}

struct LosingNames {
    let id: UUID
    let microphoneName: String?
    var corrections = 0
    var losesNames = true
    let start: @MainActor () -> Void
}

extension MeetingsModel {
    nonisolated private static let namesLogger = Logger(subsystem: "io.github.cassidy321.bilby", category: "names")
    static let mostSuggestions = 4

    func voiceEditing(of id: UUID) -> VoiceEditing? {
        reading?.key.id == id ? reading?.voices : nil
    }

    func showsLatestText(of meeting: Meeting) -> Bool {
        reading?.key == readingKey(of: meeting)
    }

    func canName(_ id: UUID) -> Bool {
        guard let meeting = meeting(id), !meeting.isReadOnly, jobs[id] == nil, showsLatestText(of: meeting),
            let text = text(of: id), text.timing != .none, !text.labels.isEmpty
        else { return false }
        return voiceEditing(of: id)?.state.isWritable == true
    }

    var hasUnsavedNames: Bool { !unsavedEdits.isEmpty }

    func name(_ voice: Voice, of id: UUID, as typed: String?) {
        guard canName(id), let current = voiceEditing(of: id)?.edits, let label = text(of: id)?.labels[voice]
        else { return }
        let edits = current.naming(label, typed)
        guard edits != current else { return }
        change(id, from: current, to: edits, undoName: localized("Voice Name"))
    }

    func merge(_ voice: Voice, into twin: Voice, of id: UUID) {
        guard canName(id), let current = voiceEditing(of: id)?.edits, let text = text(of: id),
            let label = text.labels[voice], let target = text.labels[twin]
        else { return }
        let edits = current.joining(label, to: target)
        guard edits != current else { return }
        let (old, new) = (text.names.name(of: voice), text.names.name(of: twin))
        change(
            id, from: current, to: edits, undoName: localized("Merge Voices"),
            announcing: localized("\(old) and \(new) are now the same voice"))
    }

    func separate(_ voice: Voice, of id: UUID) {
        guard canName(id), let current = voiceEditing(of: id)?.edits, let label = text(of: id)?.labels[voice]
        else { return }
        let edits = current.separating(label)
        guard edits != current else { return }
        change(
            id, from: current, to: edits, undoName: localized("Separate Voices"),
            announcing: localized("\(ownName(of: voice, in: id)) is a separate voice again"))
    }

    func speakers(of id: UUID) -> [Voice] {
        guard let text = text(of: id) else { return [] }
        let names = text.names
        return Set(text.layout.passages.filter { !$0.isRemoved }.compactMap(\.voice).map(names.root))
            .sorted { $0.rank < $1.rank }
    }

    @discardableResult
    func give(_ place: Int, of id: UUID, to voice: Voice?, madeOn transcript: Date? = nil) -> Voice? {
        guard canName(id), let current = voiceEditing(of: id)?.edits, let text = text(of: id),
            transcript.map({ $0 == text.transcript.createdAt }) != false, let turn = text.layout.turn(at: place),
            text.layout.passages[place].voice != nil
        else { return nil }
        let start: Edits
        let target: VoiceLabel
        if let voice {
            guard let label = text.labels[voice] else { return nil }
            (start, target) = (current, label)
        } else {
            (start, target) = current.addingVoice()
        }
        let segments = text.layout.passages[turn].flatMap { $0.pieces.map(\.segment) }
        let edits = start.giving(segments, of: text.transcript, to: target)
        guard edits != current else { return voice }
        let labels = text.labels(for: edits)
        let given = labels.first { $0.value == target }?.key
        let name = given.map { VoiceNames(edits, labels: labels).name(of: $0) } ?? ""
        change(
            id, from: current, to: edits, undoName: localized("Passage’s Voice"),
            announcing: localized("Passage moved to \(name)"), undone: localized("Undone: passage’s voice"),
            redone: localized("Redone: passage’s voice"))
        return given
    }

    func twin(of voice: Voice, in id: UUID, typed: String) -> Voice? {
        guard let text = text(of: id), let name = Edits.cleaned(typed)?.lowercased() else { return nil }
        let own = text.names.root(of: voice)
        return Set(text.labels.keys.map(text.names.root)).sorted { $0.rank < $1.rank }
            .first {
                $0 != own && text.names.name(of: $0).lowercased() == name && (own != .me || text.names.isNamed($0))
            }
    }

    func joined(to voice: Voice, in id: UUID) -> [Voice] {
        guard let text = text(of: id) else { return [] }
        let root = text.names.root(of: voice)
        return text.labels.keys.filter { $0 != root && text.names.root(of: $0) == root }.sorted { $0.rank < $1.rank }
    }

    func ownName(of voice: Voice, in id: UUID) -> String {
        guard let label = text(of: id)?.labels[voice] else { return voice.name }
        return voiceEditing(of: id)?.edits.ownName(of: label) ?? voice.name
    }

    func change(
        _ id: UUID, from previous: Edits, to edits: Edits, undoName: String, announcing: String? = nil,
        undone: String? = nil, redone: String? = nil
    ) {
        if reading?.key.id == id {
            show(edits, of: id, announcing: announcing)
        } else {
            bringIntoView(id)
            announcedOnReading = ChangeToAnnounce(id: id, previous: previous, announcing: announcing)
        }
        registerUndo(undoName, for: id, ofEdits: true) { model in
            model.step(undoName, of: id) { model in
                model.change(
                    id, from: edits, to: previous, undoName: undoName, announcing: undone, undone: redone,
                    redone: undone)
            }
        }
        save(edits, of: id)
    }

    private func bringIntoView(_ id: UUID) {
        show(.meetings)
        open(id)
    }

    func step(_ name: String, of id: UUID, _ apply: @escaping @MainActor (MeetingsModel) -> Void) {
        guard meeting(id) != nil else { return }
        guard jobs[id] != nil else { return apply(self) }
        let isRedo = undoManager?.isRedoing == true
        if reading?.key.id != id { bringIntoView(id) }
        announce(
            isRedo
                ? localized("Can’t redo while this meeting is being transcribed again")
                : localized("Can’t undo while this meeting is being transcribed again"), .medium)
        keepStep(name, of: id, onRedo: isRedo) { $0.step(name, of: id, apply) }
    }

    private func keepStep(
        _ name: String, of id: UUID, onRedo: Bool, _ step: @escaping @MainActor (MeetingsModel) -> Void
    ) {
        Task {
            guard let undoManager, meeting(id) != nil else { return }
            undoManager.beginUndoGrouping()
            if onRedo {
                registerUndo(name, for: id, ofEdits: true) { $0.registerUndo(name, for: id, ofEdits: true, step) }
            } else {
                registerUndo(name, for: id, ofEdits: true, step)
            }
            undoManager.endUndoGrouping()
            if onRedo { undoManager.undo() }
        }
    }

    private func show(_ edits: Edits, of id: UUID, announcing: String?) {
        guard var shown = reading, shown.key.id == id, var voices = shown.voices,
            case .text(let text) = shown.content, voices.edits.transcriptCreatedAt == edits.transcriptCreatedAt
        else { return }
        let after = VoiceNames(edits, labels: text.labels)
        let corrects = voices.edits.segments != edits.segments
        voices.edits = edits
        shown.voices = voices
        let renamed = corrects ? text.corrected(edits) : text.renamed(after)
        shown.content = .text(renamed)
        show(shown)
        announceChange(from: text.names, in: renamed, announcing: announcing)
    }

    func announceChange(from before: VoiceNames, in text: TranscriptText, announcing: String?) {
        if let announcing { return announce(announcing, .medium) }
        let after = text.names
        var told = Set<String>()
        for voice in text.labels.keys.sorted(by: { $0.rank < $1.rank })
        where before.name(of: voice) != after.name(of: voice) {
            let count = text.layout.turnCount(of: voice)
            let (old, new) = (before.name(of: voice), after.name(of: voice))
            guard told.insert("\(old)\n\(new)").inserted else { continue }
            announce(
                count == 1
                    ? localized("\(old) is now \(new), 1 passage")
                    : localized("\(old) is now \(new), \(count) passages"),
                .medium)
        }
    }

    private func save(_ edits: Edits, of id: UUID) {
        unsavedEdits[id] = edits
        onDisk(id) { await self.writeNames(of: id) }
    }

    func forgetUnsavedNames(of id: UUID) {
        unsavedEdits[id] = nil
        namesNotSaved[id] = nil
        setsNamesAside.remove(id)
    }

    func retryNames(of id: UUID) {
        onDisk(id) { await self.writeNames(of: id) }
    }

    @discardableResult
    func writeNames(of id: UUID) async -> (any Error)? {
        guard let edits = unsavedEdits[id] else { return nil }
        do {
            let counted = try await store.save(edits, for: id, settingAside: setsNamesAside.contains(id))
            if let counted { setVoiceCount(counted, of: id) }
            setsNamesAside.remove(id)
            writtenEdits[id] = .edits(edits)
            if var shown = reading, shown.key.id == id, shown.voices?.state == .setAside {
                shown.voices?.state = .writable
                show(shown)
            }
        } catch EditsError.transcriptChanged, MeetingStoreError.notFound, MeetingStoreError.newerFormat {
            Self.namesLogger.error("Voice names dropped: the meeting changed on disk")
        } catch {
            Self.namesLogger.error("Voice names not saved: \(String(describing: type(of: error)), privacy: .public)")
            let notSaved = Self.notSaved(error, corrections: hasUnsavedCorrections(id))
            namesNotSaved[id] = notSaved
            announce(notSaved, .high)
            return error
        }
        if unsavedEdits[id] == edits { unsavedEdits[id] = nil }
        namesNotSaved[id] = nil
        return nil
    }

    nonisolated static func notSaved(_ error: any Error, corrections: Bool = false) -> String {
        let isFull = (error as? CocoaError)?.code == .fileWriteOutOfSpace
        guard !corrections else {
            return isFull
                ? localized("Correction not saved: your Mac is out of space.")
                : localized("Correction not saved: Bilby can’t write to the meeting’s folder.")
        }
        return isFull
            ? localized("Voice names not saved: your Mac is out of space.")
            : localized("Voice names not saved: Bilby can’t write to the meeting’s folder.")
    }

    func hasUnsavedCorrections(_ id: UUID) -> Bool {
        guard let unsaved = unsavedEdits[id] else { return false }
        guard case .edits(let written) = writtenEdits[id] else { return unsaved.hasCorrections }
        return unsaved.segments != written.segments
    }

    func saveAllNames() async -> UUID? {
        for id in Array(unsavedEdits.keys) {
            await onDisk(id) { await self.writeNames(of: id) }.value
        }
        return unsavedEdits.keys.first
    }

    func finishTyping() {
        endTyping?()
    }

    func scanNames() async {
        if let namesScan { return await namesScan.value }
        let ids = (meetings + deleted).map(\.id)
        let scan = Task { [store] in
            let written = await store.writtenEdits(of: ids)
            for (id, stored) in written where writtenEdits[id] == nil {
                writtenEdits[id] = stored
            }
            hasScannedNames = true
        }
        namesScan = scan
        await scan.value
    }

    func suggestedNames(for voice: Voice, of id: UUID, typed: String) -> [SuggestedName] {
        guard let text = text(of: id), voiceEditing(of: id) != nil else { return [] }
        let own = text.names.isNamed(voice) ? text.names.name(of: voice) : nil
        let typed = typed.trimmingCharacters(in: .whitespaces)
        if let own, typed.lowercased() == own.lowercased() { return [] }
        let ownGroup = text.names.root(of: voice)
        let here = Set(text.labels.keys.map(text.names.root))
            .filter { $0 != ownGroup && text.names.isNamed($0) }
            .sorted { $0.rank < $1.rank }
            .map { SuggestedName(name: text.names.name(of: $0), isHere: true) }
        let elsewhere = meetings.filter { $0.id != id }.flatMap { meeting -> [SuggestedName] in
            guard case .edits(let written) = writtenEdits[meeting.id] else { return [] }
            return (unsavedEdits[meeting.id] ?? written).names.map { SuggestedName(name: $0, isHere: false) }
        }
        let start = typed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var seen = Set<String>()
        return (here + elsewhere).filter { suggestion in
            let folded = suggestion.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return seen.insert(suggestion.name.lowercased()).inserted && folded.hasPrefix(start)
                && suggestion.name.lowercased() != typed.lowercased()
                && suggestion.name.lowercased() != own?.lowercased()
        }
        .prefix(Self.mostSuggestions).map { $0 }
    }

    func risksNames(_ id: UUID, lacksTimes: Bool) -> Bool? {
        let edits: Edits
        if let unsaved = unsavedEdits[id] {
            if namesNotSaved[id] != nil {
                return unsaved.losesWorkWhenTranscribedAgain || unsaved.name(of: .microphone) != nil
            }
            edits = unsaved
        } else if let shown = voiceEditing(of: id) {
            guard shown.state == .writable else { return true }
            edits = shown.edits
        } else {
            switch writtenEdits[id] {
            case .edits(let written)?: edits = written
            case .doesNotFit?, .unreadable?, .newer?: return true
            case .absent?: return false
            case nil: return hasScannedNames ? false : nil
            }
        }
        return edits.losesWorkWhenTranscribedAgain || (lacksTimes && edits.name(of: .microphone) != nil)
    }

    func blocksTranscribing(_ id: UUID) -> Bool {
        if let shown = voiceEditing(of: id) { return shown.state == .unreadable || shown.state == .newer }
        return writtenEdits[id] == .unreadable || writtenEdits[id] == .newer
    }

    func transcribeAgain(
        _ id: UUID, with engine: Engine?, navigation: AppNavigation, _ start: @escaping @MainActor () -> Void
    ) {
        finishTyping()
        let lacksTimes = engine.map(engines.lacksTimes) ?? false
        if let risks = risksNames(id, lacksTimes: lacksTimes) {
            return risks ? askToLoseNames(id, lacksTimes: lacksTimes, navigation: navigation, start) : start()
        }
        Task { [store] in
            let written = await store.writtenEdits(of: [id])
            if writtenEdits[id] == nil { writtenEdits[id] = written[id] ?? .absent }
            if risksNames(id, lacksTimes: lacksTimes) == true {
                askToLoseNames(id, lacksTimes: lacksTimes, navigation: navigation, start)
            } else {
                start()
            }
        }
    }

    private func askToLoseNames(
        _ id: UUID, lacksTimes: Bool, navigation: AppNavigation, _ start: @escaping @MainActor () -> Void
    ) {
        guard navigation.isMainWindowFree else { return }
        let edits = knownEdits(of: id)
        let microphone = lacksTimes ? nil : microphoneName(id)
        afterLosingNames = LosingNames(
            id: id, microphoneName: microphone, corrections: corrections(of: id, in: edits),
            losesNames: edits.map {
                $0.losesNamesWhenTranscribedAgain || ($0.name(of: .microphone) != nil && microphone == nil)
            }
                ?? true,
            start: start)
        navigation.confirmLosingNames(of: id)
    }

    func loseNames(of id: UUID) {
        guard let pending = afterLosingNames, pending.id == id else { return }
        afterLosingNames = nil
        namesConsented.insert(id)
        pending.start()
    }

    func keepNames() {
        afterLosingNames = nil
    }

    func mayTranscribe(_ id: UUID, with engine: Engine?, whenUnread: Bool = true) -> Bool {
        let lacksTimes = engine.map(engines.lacksTimes) ?? false
        return namesConsented.contains(id) || risksNames(id, lacksTimes: lacksTimes).map { !$0 } ?? whenUnread
    }

    private func knownEdits(of id: UUID) -> Edits? {
        if let edits = unsavedEdits[id] ?? voiceEditing(of: id).flatMap({ $0.state == .writable ? $0.edits : nil }) {
            return edits
        }
        guard case .edits(let written) = writtenEdits[id] else { return nil }
        return written
    }

    private func corrections(of id: UUID, in edits: Edits?) -> Int {
        guard let edits else { return 0 }
        if let text = text(of: id), voiceEditing(of: id)?.edits == edits {
            return text.layout.correctedCount + text.layout.givenCount
        }
        return edits.segments.count { $0.text != nil || $0.voice != nil }
    }

    private func microphoneName(_ id: UUID) -> String? {
        guard namesNotSaved[id] == nil else { return nil }
        if let edits = unsavedEdits[id] ?? voiceEditing(of: id)?.edits { return edits.name(of: .microphone) }
        guard case .edits(let written) = writtenEdits[id] else { return nil }
        return written.name(of: .microphone)
    }
}
