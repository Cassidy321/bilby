import Foundation
import Observation

public enum SettingsTab: Hashable, Sendable {
    case general
    case engines
}

enum SettingsDialog: Hashable, Identifiable {
    case addEngine
    case changeKey(UUID)
    case repairKey(UUID)
    case removeEngine(UUID)
    case eraseMeetings([UUID])
    case loseVoiceNames(UUID)

    var id: Self { self }
}

@MainActor
@Observable
public final class AppNavigation {
    public private(set) var settings: SettingsTab?
    private(set) var dialog: SettingsDialog?
    private(set) var meetingsAwaitingEngine: [UUID] = []
    private(set) var editedEngine: UUID?
    private(set) var editReason: String?
    var isChoosingFiles = false
    var isAskingToQuit = false
    private var dialogOpenedSettings = false
    @ObservationIgnored var openMainWindow: (() -> Void)?

    public init() {}

    var isMainWindowFree: Bool { settings == nil && dialog == nil && !isChoosingFiles }

    var acceptsCommands: Bool { isMainWindowFree && !isAskingToQuit }

    public func openSettings(_ tab: SettingsTab? = nil) {
        guard dialog == nil else { return }
        settings = tab ?? settings ?? .general
    }

    func closeSettings() {
        settings = nil
        dialog = nil
        dialogOpenedSettings = false
        meetingsAwaitingEngine = []
        editedEngine = nil
        editReason = nil
    }

    func edit(_ engine: UUID, reason: String? = nil) {
        guard isMainWindowFree else { return }
        editedEngine = engine
        editReason = reason
        settings = .engines
    }

    func repairKey(of engine: UUID) {
        guard isMainWindowFree else { return }
        dialog = .repairKey(engine)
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

    func confirmLosingNames(of meeting: UUID) {
        guard isMainWindowFree else { return }
        dialog = .loseVoiceNames(meeting)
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
