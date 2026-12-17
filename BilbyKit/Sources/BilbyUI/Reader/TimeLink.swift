import Foundation

enum TimeLink {
    private static let scheme = "bilby-time"

    static func marked(_ time: TimeInterval) -> String {
        "[\(Wording.position(time))](\(scheme):\(time))"
    }

    static func text(_ marked: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: marked, options: options)) ?? AttributedString(marked)
    }

    static func url(_ time: TimeInterval) -> URL? {
        URL(string: "\(scheme):\(time)")
    }

    static func time(of link: Any) -> TimeInterval? {
        guard let url = link as? URL, url.scheme == scheme else { return nil }
        return TimeInterval(url.absoluteString.dropFirst(scheme.count + 1))
    }
}
