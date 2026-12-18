import AppKit

@MainActor
final class QuitAlert: DepartureHost {
    static let attempts = 120
    static let pause = Duration.milliseconds(25)

    private var alert: NSAlert?
    private weak var closing: NSWindow?
    private var escape: Any?
    private let shownWindow: @MainActor () -> NSWindow?
    private let bringBack: @MainActor () -> Void
    private let isAsking: @MainActor (Bool) -> Void
    private let present: @MainActor (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void

    init(
        shownWindow: @escaping @MainActor () -> NSWindow? = { QuitAlert.shownWindow() },
        bringBack: @escaping @MainActor () -> Void,
        isAsking: @escaping @MainActor (Bool) -> Void = { _ in },
        present: @escaping @MainActor (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void = {
            alert, window, handler in alert.beginSheetModal(for: window, completionHandler: handler)
        }
    ) {
        self.shownWindow = shownWindow
        self.bringBack = bringBack
        self.isAsking = isAsking
        self.present = present
    }

    func ask(_ question: QuitQuestion, answer: @escaping @MainActor (Departure.Answer) -> Void) {
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        for choice in question.choices { alert.addButton(withTitle: choice.title) }
        stayOnEscape(alert, question)
        self.alert = alert
        isAsking(true)
        bringBack()
        show(alert, question, answer: answer, attempts: Self.attempts)
    }

    private func stayOnEscape(_ alert: NSAlert, _ question: QuitQuestion) {
        guard let stay = question.choices.firstIndex(where: { $0.answer == .stay }) else { return }
        let button = alert.buttons[stay]
        guard stay == 0 else {
            button.keyEquivalent = "\u{1b}"
            return
        }
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak alert, weak button] event in
            guard event.window === alert?.window, event.isCancel else { return event }
            button?.performClick(nil)
            return nil
        }
    }

    private func forget() {
        isAsking(false)
        closing = alert?.window
        alert = nil
        escape.map(NSEvent.removeMonitor)
        escape = nil
    }

    private func show(
        _ alert: NSAlert, _ question: QuitQuestion, answer: @escaping @MainActor (Departure.Answer) -> Void,
        attempts: Int
    ) {
        guard self.alert === alert else { return }
        guard let window = shownWindow(), window !== closing else {
            guard attempts > 0 else {
                forget()
                answer(.stay)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: Self.pause)
                self?.show(alert, question, answer: answer, attempts: attempts - 1)
            }
            return
        }
        present(alert, window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, self.alert === alert else { return }
                self.forget()
                let chosen = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                answer(question.choices.indices.contains(chosen) ? question.choices[chosen].answer : .stay)
            }
        }
    }

    func dismissQuestion() {
        guard let alert else { return }
        forget()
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

    func finishTerminating(_ quits: Bool) {
        NSApp.reply(toApplicationShouldTerminate: quits)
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
