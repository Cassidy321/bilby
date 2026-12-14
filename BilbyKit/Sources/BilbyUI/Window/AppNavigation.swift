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
    case eraseMeetings([UUID])

    var id: Self { self }
}

@MainActor
@Observable
public final class AppNavigation {
    public private(set) var settings: SettingsTab?
    private(set) var dialog: SettingsDialog?
    private(set) var meetingsAwaitingEngine: [UUID] = []
    var isChoosingFiles = false
    private var dialogOpenedSettings = false

    public init() {}

    var isMainWindowFree: Bool { settings == nil && dialog == nil && !isChoosingFiles }

    public func openSettings(_ tab: SettingsTab? = nil) {
        guard dialog == nil else { return }
        settings = tab ?? settings ?? .general
    }

    func closeSettings() {
        settings = nil
        dialog = nil
        dialogOpenedSettings = false
        meetingsAwaitingEngine = []
    }

    func addEngine() {
        guard dialog == nil else { return }
        dialogOpenedSettings = settings == nil
        settings = .engines
        dialog = .addEngine
    }

    func addEngine(toTranscribe meetings: [UUID]) {
        guard isMainWindowFree else { return }
        meetingsAwaitingEngine = meetings
        dialog = .addEngine
    }

    func chooseFiles() {
        guard isMainWindowFree else { return }
        isChoosingFiles = true
    }

    func confirmErasing(_ meetings: [UUID]) {
        guard isMainWindowFree, !meetings.isEmpty else { return }
        dialog = .eraseMeetings(meetings)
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
            finishDialog()
        }
    }

    func finishDialog() {
        dialogOpenedSettings = false
        dialog = nil
        meetingsAwaitingEngine = []
    }
}
