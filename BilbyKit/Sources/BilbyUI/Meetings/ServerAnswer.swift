import Foundation

enum ServerAnswer {
    static let longest = 240

    static func shown(_ message: String, hiding key: String?) -> String? {
        var text = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            text = hidingKey(key, in: text)
        }
        guard !text.isEmpty else { return nil }
        return text.count > longest ? "\(text.prefix(longest - 1))…" : text
    }

    private static func hidingKey(_ key: String, in text: String) -> String {
        let mask = MaskedKey(key: key).shown
        var result = text.replacingOccurrences(of: key, with: mask)
        let token = /[A-Za-z0-9_\-\.\*]{8,}/
        for match in result.matches(of: token).reversed() {
            let found = String(match.output).trimmingCharacters(in: CharacterSet(charactersIn: ".*"))
            guard found.count >= 8, key.contains(found) || found.contains(key) else { continue }
            result.replaceSubrange(match.range, with: mask)
        }
        return result
    }
}
