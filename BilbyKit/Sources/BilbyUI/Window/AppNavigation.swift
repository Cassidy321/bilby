import Foundation
import Observation

public enum SettingsTab: Hashable, Sendable {
    case general
    case engines
}

enum SettingsDialog: Hashable, Identifiable {
    case addEngine
    case changeKey(UUID)
    case removeEngine(UUID)

    var id: Self { self }
}

@MainActor
@Observable
public final class AppNavigation {
    public private(set) var settings: SettingsTab?
    private(set) var dialog: SettingsDialog?
    private var dialogOpenedSettings = false

    public init() {}

    public func openSettings(_ tab: SettingsTab? = nil) {
        guard dialog == nil else { return }
        settings = tab ?? settings ?? .general
    }

    func closeSettings() {
        settings = nil
        dialog = nil
        dialogOpenedSettings = false
    }

    func addEngine() {
        guard dialog == nil else { return }
        dialogOpenedSettings = settings == nil
        settings = .engines
        dialog = .addEngine
    }

    func open(_ dialog: SettingsDialog) {
        guard self.dialog == nil, settings != nil else { return }
        self.dialog = dialog
    }

    func cancelDialog() {
        guard dialog != nil else { return }
        if dialogOpenedSettings {
            closeSettings()
        } else {
            dialog = nil
        }
    }

    func finishDialog() {
        dialogOpenedSettings = false
        dialog = nil
    }
}
