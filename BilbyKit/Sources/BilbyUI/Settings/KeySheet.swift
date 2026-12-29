import AppKit
import BilbyEngines
import SwiftUI

struct KeySheet: View {
    let meetings: MeetingsModel
    let engine: Engine
    let navigation: AppNavigation
    let retries: Bool
    private let waiting: Int
    @State private var key = ""
    @FocusState private var isFocused: Bool

    init(meetings: MeetingsModel, engine: Engine, navigation: AppNavigation, retries: Bool) {
        self.meetings = meetings
        self.engine = engine
        self.navigation = navigation
        self.retries = retries
        waiting = retries ? meetings.waitingForKey(of: engine).count : 0
    }

    private var engines: EnginesModel { meetings.engines }
    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var confirmTitle: LocalizedStringKey {
        guard retries else { return "Save and Test" }
        return waiting > 1 ? "Save and Retry \(waiting) Meetings" : "Save and Retry"
    }

    var body: some View {
        let shared = engines.sharing(engine)
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(text: Text("New key for \(engines.account(for: engine)?.name ?? "")", bundle: .module))
                .padding(.bottom, SheetSize.titleGap)
            InputField(label: localized("API key"), text: $key, isSecret: true)
                .focused($isFocused)
                .padding(.bottom, SheetSize.captionGap)
            KeychainCaption("Stored in your Mac’s Keychain.")
            if !shared.isEmpty {
                Caption("Also used by \(shared.map(\.name).formatted(.list(type: .and))).")
                    .padding(.top, 2)
            }
            SheetActions(
                confirmTitle: Text(confirmTitle, bundle: .module), isEnabled: !trimmed.isEmpty,
                cancel: navigation.cancelDialog
            ) {
                guard !NSApp.currentEvent.isKeyRepeat else { return }
                if retries {
                    meetings.saveKey(trimmed, andRetryWith: engine)
                } else {
                    engines.changeKey(trimmed, testing: engine)
                }
                navigation.finishDialog()
            }
        }
        .sheetFrame(width: PanelSize.smallSheet)
        .onAppear { isFocused = true }
    }
}
