import BilbyStorage
import Foundation

extension MeetingTrash {
    public static func folder(_ trash: URL) -> MeetingTrash {
        MeetingTrash { item in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let trashed = trash.appending(path: "\(item.lastPathComponent) \(UUID().uuidString)")
            try FileManager.default.moveItem(at: item, to: trashed)
            return trashed
        }
    }

    public static let failing = MeetingTrash { _ in throw CocoaError(.fileWriteNoPermission) }
}
