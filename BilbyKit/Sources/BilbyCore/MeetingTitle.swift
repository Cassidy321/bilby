import Foundation

public enum MeetingTitle {
    public static func fromFileName(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let words = base.split(whereSeparator: { "-_ .".contains($0) })
        let title = words.joined(separator: " ")
        guard let first = title.first else { return fileName }
        return first.uppercased() + title.dropFirst()
    }
}
