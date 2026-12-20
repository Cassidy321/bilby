import Foundation

public enum Launch: Equatable, Sendable {
    case firstInstall
    case sameVersion
    case updated(from: String)
}

public enum LaunchHistory {
    static let key = "LastLaunchedVersion"

    @discardableResult
    public static func record(_ version: String, in defaults: UserDefaults = .standard) -> Launch {
        let last = defaults.string(forKey: key)
        defaults.set(version, forKey: key)
        guard let last else { return .firstInstall }
        return last == version ? .sameVersion : .updated(from: last)
    }
}
