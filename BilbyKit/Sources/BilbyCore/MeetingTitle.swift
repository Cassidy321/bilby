import Foundation

public enum MeetingTitle {
    public static func fromFileName(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let words = base.split(whereSeparator: { "-_ .".contains($0) })
        let title = words.joined(separator: " ")
        guard let first = title.first else { return fileName }
        return first.uppercased() + title.dropFirst()
    }

    public static func cleaned(_ typed: String) -> String {
        typed.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
