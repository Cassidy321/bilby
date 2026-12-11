import Observation

public enum SettingsTab: Hashable, Sendable {
    case general
    case engines
}

@MainActor
@Observable
public final class AppNavigation {
    public var settings: SettingsTab?
    var addingEngine = false

    public init() {}

    public func openSettings(_ tab: SettingsTab? = nil) {
        settings = tab ?? settings ?? .general
    }

    func addEngine() {
        settings = .engines
        addingEngine = true
    }
}
