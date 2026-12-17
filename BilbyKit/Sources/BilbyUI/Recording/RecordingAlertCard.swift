import SwiftUI

struct RecordingAlertCard: View {
    let recording: OngoingRecording
    let giveFocusBack: () -> Void

    var body: some View {
        if let alert = recording.alert {
            AlertCard(alert: alert, recording: recording, giveFocusBack: giveFocusBack)
                .id(alert.kind)
        }
    }
}

private struct AlertCard: View {
    let alert: RecordingAlert
    let recording: OngoingRecording
    let giveFocusBack: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            CardTitle(badge: alert.badge, title: RecordingText.title(of: alert))
            Text(RecordingText.explanation(of: alert, in: recording))
                .textStyle(.body)
                .monospacedDigit()
                .foregroundStyle(Color(.text2))
                .fixedSize(horizontal: false, vertical: true)
            if let remedy {
                Button {
                    if isFocused { giveFocusBack() }
                    remedy.action()
                } label: {
                    remedy.title
                }
                .buttonStyle(.bilby)
                .focused($isFocused)
                .padding(.top, Spacing.space1)
            }
        }
        .statusCardChrome()
        .frame(maxWidth: RecordingSize.facts)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Alert", bundle: .module))
        .onDisappear {
            if isFocused { giveFocusBack() }
        }
    }

    private var remedy: (title: Text, action: () -> Void)? {
        switch alert.kind {
        case .nothingHeard: (Text("Open Mac Settings…", bundle: .module), MacSettings.callAudio.open)
        case .lowDisk: (Text("Open Storage…", bundle: .module), MacSettings.storage.open)
        case .speakers: (Text("Got It", bundle: .module), recording.dismissSpeakers)
        case .voiceLost, .microphoneChanged: nil
        }
    }
}
