import Foundation

public enum EngineAddress: Equatable, Sendable {
    case usable(URL)
    case incomplete
    case holdsPassword

    public init(_ text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false
        else {
            self = .incomplete
            return
        }
        self = url.user() == nil && url.password() == nil ? .usable(url) : .holdsPassword
    }

    public var url: URL? {
        guard case .usable(let url) = self else { return nil }
        return url
    }
}
