import AppKit
import SwiftUI

extension View {
    func recordingSupport(_ recording: RecordingModel, canAlert: Bool) -> some View {
        background {
            Color.clear
                .notEnoughSpaceAlert(recording, isActive: canAlert)
        }
        .background { ShortcutRefresher(recording: recording) }
        .task { await recording.permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await recording.permissions.refresh() }
        }
    }

    private func notEnoughSpaceAlert(_ recording: RecordingModel, isActive: Bool) -> some View {
        alert(
            Text("Not enough space to record", bundle: .module),
            isPresented: Binding {
                isActive && recording.spaceLeft != nil
            } set: { shown in
                if !shown { recording.spaceLeft = nil }
            }, presenting: recording.spaceLeft
        ) { _ in
            Button {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
            Button(action: MacSettings.storage.open) {
                Text("Open Storage…", bundle: .module)
            }
        } message: { available in
            Text(RecordingText.notEnoughSpace(available))
        }
    }
}

private struct ShortcutRefresher: View {
    private struct Shortcuts: Equatable {
        let isShown: Bool
        let canStop: Bool
        let canMute: Bool
    }

    let recording: RecordingModel

    var body: some View {
        Color.clear
            .onChange(of: Shortcuts(isShown: recording.isShown, canStop: recording.canStop, canMute: recording.canMute))
        {
            Task { MainMenu.refreshShortcuts() }
        }
    }
}
