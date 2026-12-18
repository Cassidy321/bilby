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

struct LosingNames {
    let id: UUID
    let microphoneName: String?
    let start: @MainActor () -> Void
}

extension MeetingsModel {
    nonisolated private static let namesLogger = Logger(subsystem: "io.github.cassidy321.bilby", category: "names")
    static let mostSuggestions = 4

    func voiceEditing(of id: UUID) -> VoiceEditing? {
        reading?.key.id == id ? reading?.voices : nil
    }

    func canName(_ id: UUID) -> Bool {
        guard let meeting = meeting(id), !meeting.isReadOnly, jobs[id] == nil, let text = text(of: id),
            text.timing != .none, !text.labels.isEmpty
        else { return false }
        return voiceEditing(of: id)?.state.isWritable == true
    }

    var hasUnsavedNames: Bool { !unsavedEdits.isEmpty }

    func name(_ voice: Voice, of id: UUID, as typed: String?) {
        guard canName(id), let current = voiceEditing(of: id)?.edits, let label = text(of: id)?.labels[voice]
        else { return }
        let edits = current.naming(label, typed)
        guard edits != current else { return }
        change(id, from: current, to: edits)
    }

    private func change(_ id: UUID, from previous: Edits, to edits: Edits) {
        show(edits, of: id)
        registerUndo(localized("Voice Name"), for: id) { model in
            guard model.meeting(id) != nil, model.jobs[id] == nil else { return }
            model.change(id, from: edits, to: previous)
        }
        save(edits, of: id)
    }

    private func show(_ edits: Edits, of id: UUID) {
        guard var shown = reading, shown.key.id == id, var voices = shown.voices,
            case .text(let text) = shown.content, voices.edits.transcriptCreatedAt == edits.transcriptCreatedAt
        else { return }
        let before = text.names
        let after = VoiceNames(edits, labels: text.labels)
        voices.edits = edits
        shown.voices = voices
        let renamed = text.renamed(after)
        shown.content = .text(renamed)
        show(shown)
        for voice in text.labels.keys where before.name(of: voice) != after.name(of: voice) {
            let count = renamed.layout.turnCount(of: voice)
            let (old, new) = (before.name(of: voice), after.name(of: voice))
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
            try await store.save(edits, for: id, settingAside: setsNamesAside.contains(id))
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
            namesNotSaved[id] = Self.notSaved(error)
            announce(Self.notSaved(error), .high)
            return error
        }
        if unsavedEdits[id] == edits { unsavedEdits[id] = nil }
        namesNotSaved[id] = nil
        return nil
    }

    nonisolated static func notSaved(_ error: any Error) -> String {
        (error as? CocoaError)?.code == .fileWriteOutOfSpace
            ? localized("Voice names not saved: your Mac is out of space.")
            : localized("Voice names not saved: Bilby can’t write to the meeting’s folder.")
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
        }
        namesScan = scan
        await scan.value
    }

    func suggestedNames(for voice: Voice, of id: UUID, typed: String) -> [SuggestedName] {
        guard let text = text(of: id), let edits = voiceEditing(of: id)?.edits else { return [] }
        let own = text.names.isNamed(voice) ? text.names.name(of: voice) : nil
        let typed = typed.trimmingCharacters(in: .whitespaces)
        if let own, typed.lowercased() == own.lowercased() { return [] }
        let here = edits.names.map { SuggestedName(name: $0, isHere: true) }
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
            if namesNotSaved[id] != nil { return !unsaved.names.isEmpty }
            edits = unsaved
        } else if let shown = voiceEditing(of: id) {
            guard shown.state == .writable else { return true }
            edits = shown.edits
        } else {
            switch writtenEdits[id] {
            case .edits(let written)?: edits = written
            case .doesNotFit?, .unreadable?, .newer?: return true
            case .absent?: return false
            case nil: return namesScan == nil ? nil : false
            }
        }
        return edits.losesNamesWhenTranscribedAgain || (lacksTimes && edits.name(of: .microphone) != nil)
    }

    func blocksTranscribing(_ id: UUID) -> Bool {
        if let shown = voiceEditing(of: id) { return shown.state == .unreadable || shown.state == .newer }
        return writtenEdits[id] == .unreadable || writtenEdits[id] == .newer
    }

    func transcribeAgain(
        _ id: UUID, with engine: Engine?, navigation: AppNavigation, _ start: @escaping @MainActor () -> Void
    ) {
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
        afterLosingNames = LosingNames(
            id: id, microphoneName: lacksTimes ? nil : microphoneName(id), start: start)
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

    func mayTranscribe(_ id: UUID, with engine: Engine?) -> Bool {
        let lacksTimes = engine.map(engines.lacksTimes) ?? false
        return namesConsented.contains(id) || risksNames(id, lacksTimes: lacksTimes) != true
    }

    private func microphoneName(_ id: UUID) -> String? {
        guard namesNotSaved[id] == nil else { return nil }
        if let edits = unsavedEdits[id] ?? voiceEditing(of: id)?.edits { return edits.name(of: .microphone) }
        guard case .edits(let written) = writtenEdits[id] else { return nil }
        return written.name(of: .microphone)
    }
}
