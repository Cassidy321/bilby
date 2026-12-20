import AppKit

@MainActor
enum RelaunchGuard {
    static func isClear(recording: RecordingModel, navigation: AppNavigation) -> Bool {
        guard recording.current == nil, navigation.dialog == nil, !navigation.isAskingToQuit,
            !navigation.isChoosingFiles, NSApp.modalWindow == nil
        else { return false }
        return NSApp.windows.allSatisfy { window in
            guard window.isVisible else { return true }
            if window is AnchoredPanel { return false }
            guard let sheet = window.attachedSheet else { return true }
            return navigation.settings != nil && sheet.attachedSheet == nil
        }
    }
}
