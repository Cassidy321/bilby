import BilbyCore
import Foundation
import UniformTypeIdentifiers

struct MediaFile: Hashable, Identifiable {
    static let types: [UTType] = [.audio, .movie]

    let url: URL
    var size: Int64?

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var title: String { MeetingTitle.fromFileName(name) }
    var isReadable: Bool { Self.isReadable(url) }

    var kind: String {
        url.pathExtension.isEmpty ? localized("File") : url.pathExtension.uppercased()
    }

    static func isReadable(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return types.contains { type.conforms(to: $0) }
    }

    static func measured(_ files: [MediaFile]) async -> [MediaFile] {
        files.map { file in
            let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return MediaFile(url: file.url, size: size.map(Int64.init))
        }
    }
}

struct FileHover: Equatable {
    static let shownFiles = 4
    static let shownRefusals = 2

    var accepted: [MediaFile]
    var refused: [MediaFile]

    init(_ urls: [URL]) {
        let files = urls.map { MediaFile(url: $0) }
        accepted = files.filter(\.isReadable).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        refused = files.filter { !$0.isReadable }
    }

    var canDrop: Bool { !accepted.isEmpty }

    func dims(_ day: Date, today: Date) -> Bool {
        canDrop && !Calendar.current.isDate(day, inSameDayAs: today)
    }
}
