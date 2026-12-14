import AppKit

@MainActor
final class QuitAlert: DepartureHost {
    static let attempts = 120
    static let pause = Duration.milliseconds(25)

    private var alert: NSAlert?
    private let shownWindow: @MainActor () -> NSWindow?
    private let bringBack: @MainActor () -> Void
    private let present: @MainActor (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void

    init(
        shownWindow: @escaping @MainActor () -> NSWindow? = { QuitAlert.shownWindow() },
        bringBack: @escaping @MainActor () -> Void,
        present: @escaping @MainActor (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void = {
            alert, window, handler in alert.beginSheetModal(for: window, completionHandler: handler)
        }
    ) {
        self.shownWindow = shownWindow
        self.bringBack = bringBack
        self.present = present
    }

    func ask(_ question: QuitQuestion, answer: @escaping @MainActor (Departure.Answer) -> Void) {
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        alert.addButton(withTitle: localized("Quit When Done"))
        alert.addButton(withTitle: localized("Quit Now"))
        alert.addButton(withTitle: localized("Don’t Quit")).keyEquivalent = "\u{1b}"
        self.alert = alert
        bringBack()
        show(alert, answer: answer, attempts: Self.attempts)
    }

    private func show(_ alert: NSAlert, answer: @escaping @MainActor (Departure.Answer) -> Void, attempts: Int) {
        guard self.alert === alert else { return }
        guard let window = shownWindow() else {
            guard attempts > 0 else {
                self.alert = nil
                answer(.stay)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: Self.pause)
                self?.show(alert, answer: answer, attempts: attempts - 1)
            }
            return
        }
        present(alert, window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, self.alert === alert else { return }
                self.alert = nil
                switch response {
                case .alertFirstButtonReturn: answer(.quitWhenDone)
                case .alertSecondButtonReturn: answer(.quitNow)
                default: answer(.stay)
                }
            }
        }
    }

    func dismissQuestion() {
        guard let alert else { return }
        self.alert = nil
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .abort)
    }

    func hide() {
        NSApp.hide(nil)
    }

    func show() {
        NSApp.unhide(nil)
    }

    func terminate() {
        NSApp.terminate(nil)
    }

    static func shownWindow() -> NSWindow? {
        let candidate =
            NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.sheetParent == nil }
        guard var window = candidate, window.isVisible, !NSApp.isHidden else { return nil }
        while let sheet = window.attachedSheet {
            window = sheet
        }
        return window
    }
}
