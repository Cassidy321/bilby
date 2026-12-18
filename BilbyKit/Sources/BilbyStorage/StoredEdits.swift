import BilbyCore
import Foundation

public enum StoredEdits: Equatable, Sendable {
    case absent
    case edits(Edits)
    case doesNotFit
    case unreadable
    case newer
}

public enum EditsError: Error, Equatable {
    case transcriptChanged
}

extension MeetingStore {
    public static let editsFile = "edits.json"
    static let setAsideName = "edits.old"

    public func edits(for id: UUID, fitting transcript: Transcript) -> StoredEdits {
        let data: Data
        do {
            data = try Data(contentsOf: currentFolder(for: id).appending(path: Self.editsFile))
        } catch CocoaError.fileReadNoSuchFile {
            return .absent
        } catch {
            return .unreadable
        }
        guard Self.formatVersion(of: data) <= Edits.currentFormatVersion else { return .newer }
        guard let edits = try? BilbyJSON.decoder().decode(Edits.self, from: data), edits.fits(transcript) else {
            return .doesNotFit
        }
        return .edits(edits)
    }

    public func writtenEdits(of ids: [UUID]) -> [UUID: StoredEdits] {
        var written: [UUID: StoredEdits] = [:]
        for id in ids {
            let data: Data
            do {
                data = try Data(contentsOf: currentFolder(for: id).appending(path: Self.editsFile))
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch {
                written[id] = .unreadable
                continue
            }
            if Self.formatVersion(of: data) > Edits.currentFormatVersion {
                written[id] = .newer
            } else if let edits = try? BilbyJSON.decoder().decode(Edits.self, from: data) {
                written[id] = .edits(edits)
            } else {
                written[id] = .doesNotFit
            }
        }
        return written
    }

    @discardableResult
    public func save(_ edits: Edits, for id: UUID, settingAside: Bool) throws -> Int? {
        let data = try contents(of: Self.transcriptFile, in: folder(for: id), for: id)
        guard let stamp = try? BilbyJSON.decoder().decode(Stamp.self, from: data),
            BilbyJSON.wholeSeconds(stamp.createdAt) == BilbyJSON.wholeSeconds(edits.transcriptCreatedAt)
        else { throw EditsError.transcriptChanged }
        try refuseNewer(Self.editsFile, than: Edits.currentFormatVersion, for: id)
        if settingAside { try setEditsAside(of: id) }
        try write(BilbyJSON.encoder().encode(edits), to: Self.editsFile, for: id)
        return try? count(edits, of: id, from: data)
    }

    private func count(_ edits: Edits, of id: UUID, from data: Data) throws -> Int? {
        let meeting = try self.meeting(id)
        guard let counted = meeting.transcription.result?.voices, !meeting.isReadOnly else { return nil }
        let transcript = try BilbyJSON.decoder().decode(Transcript.self, from: data)
        guard let count = edits.voiceCount(in: transcript), count != counted else { return nil }
        try update(id) { $0.transcription.result?.voices = count }
        return count
    }

    func carriedEdits(to transcript: Transcript, for id: UUID) throws -> (edits: Edits, setsAside: Bool)? {
        guard FileManager.default.fileExists(atPath: url(of: Self.editsFile, for: id).path) else { return nil }
        let carried = Edits(transcriptCreatedAt: transcript.createdAt)
        guard let old = try? self.transcript(for: id) else { return (carried, true) }
        switch edits(for: id, fitting: old) {
        case .absent: return nil
        case .edits(let edits): return (edits.carried(to: transcript), false)
        case .doesNotFit: return (carried, true)
        case .unreadable: throw CocoaError(.fileReadUnknown)
        case .newer: throw MeetingStoreError.newerFormat(id)
        }
    }

    private struct Stamp: Decodable {
        let createdAt: Date
    }

    func setEditsAside(of id: UUID) throws {
        let folder = folder(for: id)
        let current = folder.appending(path: Self.editsFile)
        guard FileManager.default.fileExists(atPath: current.path) else { return }
        var number = 1
        while true {
            let name = number == 1 ? "\(Self.setAsideName).json" : "\(Self.setAsideName) \(number).json"
            do {
                try FileManager.default.moveItem(at: current, to: folder.appending(path: name))
                return
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }
}
