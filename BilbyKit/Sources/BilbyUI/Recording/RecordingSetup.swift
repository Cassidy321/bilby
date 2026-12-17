import BilbyAudio
import SwiftUI

struct RecordingSetup: View {
    private enum Field {
        case microphone
        case callAudio
        case record
    }

    let permissions: RecordingPermissions
    let record: () -> Void
    let cancel: () -> Void
    @FocusState private var focus: Field?

    private var isReady: Bool { permissions.microphone == .granted }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Two permissions before your first recording", bundle: .module)
                    .textStyle(.column)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 14)
                Hairline()
                PermissionRow(
                    symbol: "mic", title: Text("Microphone", bundle: .module),
                    note: permissions.microphone == .denied
                        ? Text("Bilby doesn’t have access to the microphone.", bundle: .module)
                        : Text("For your voice.", bundle: .module),
                    isRefused: permissions.microphone == .denied
                ) { microphoneAnswer }
                Hairline()
                PermissionRow(
                    symbol: "speaker.wave.2", title: Text("Call audio", bundle: .module),
                    note: permissions.hasAskedForCallAudio
                        ? Text("If you said no, Bilby will tell you during the call.", bundle: .module)
                        : Text(
                            "For everyone else’s voices. Bilby doesn’t record your screen or your windows.",
                            bundle: .module)
                ) { callAudioAnswer }
                Hairline()
                Caption(
                    "macOS will ask you to confirm each one. You can change your mind in System Settings, Privacy & Security."
                )
                .padding(.top, 10)
                Text("Tell the people in the call that you’re recording it.", bundle: .module)
                    .textStyle(.body)
                    .padding(.top, 14)
                actions
                    .padding(.top, 20)
            }
            .foregroundStyle(Color(.text))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: RecordingSize.setup)
            .padding(.horizontal, ReaderSize.margin)
            .padding(.top, RecordingSize.setupTop)
            .padding(.bottom, ReaderSize.margin)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Two permissions before your first recording", bundle: .module))
        .onAppear {
            VoiceOver.say(localized("Two permissions before your first recording"))
            moveFocus()
        }
        .onChange(of: permissions.microphone) { _, access in
            switch access {
            case .granted: VoiceOver.say(localized("Microphone allowed"))
            case .denied: VoiceOver.say(localized("Bilby doesn’t have access to the microphone."))
            case .notAsked, nil: break
            }
            moveFocus()
        }
        .onChange(of: permissions.waitingFor) { _, question in
            if question == nil { moveFocus() }
        }
    }

    @ViewBuilder private var microphoneAnswer: some View {
        if permissions.waitingFor == .microphone {
            WaitingForAnswer()
        } else {
            switch permissions.microphone {
            case .granted:
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                        .icon(IconSize.checkmark, weight: .semibold)
                        .accessibilityHidden(true)
                    Text("Allowed", bundle: .module)
                }
                .textStyle(.small)
                .foregroundStyle(Color(.text2))
            case .denied:
                Button(action: MacSettings.microphone.open) { Text("Open Mac Settings…", bundle: .module) }
                    .buttonStyle(.bilby(size: .small))
                    .keyboardShortcut(shortcut(for: .microphone))
                    .focused($focus, equals: .microphone)
            case .notAsked, nil:
                askButton(Text("Allow the microphone…", bundle: .module), field: .microphone) {
                    await permissions.askForTheMicrophone()
                }
            }
        }
    }

    @ViewBuilder private var callAudioAnswer: some View {
        if permissions.waitingFor == .callAudio {
            WaitingForAnswer()
        } else if permissions.hasAskedForCallAudio {
            Caption("Requested from macOS")
        } else {
            askButton(Text("Allow the call audio…", bundle: .module), field: .callAudio) {
                await permissions.askForTheCallAudio()
            }
        }
    }

    private func askButton(_ spoken: Text, field: Field, ask: @escaping () async -> Void) -> some View {
        Button {
            Task { await ask() }
        } label: {
            Text("Allow…", bundle: .module)
        }
        .buttonStyle(.bilby(size: .small))
        .accessibilityLabel(spoken)
        .keyboardShortcut(shortcut(for: field))
        .disabled(permissions.waitingFor != nil)
        .focused($focus, equals: field)
    }

    private var actions: some View {
        HStack(spacing: Spacing.space2) {
            if !isReady, permissions.waitingFor != .microphone {
                Caption("Allow the microphone first.")
            }
            Spacer(minLength: 0)
            Button(action: cancel) { Text("Cancel", bundle: .module) }
                .buttonStyle(.bilby)
                .keyboardShortcut(.cancelAction)
            Button(action: record) { RecordLabel(isEnabled: isReady) }
                .buttonStyle(.bilby(.primary))
                .keyboardShortcut(shortcut(for: .record))
                .disabled(!isReady)
                .focused($focus, equals: .record)
        }
    }

    private var next: Field {
        !isReady ? .microphone : permissions.hasAskedForCallAudio ? .record : .callAudio
    }

    private func moveFocus() {
        focus = next
    }

    private func shortcut(for field: Field) -> KeyboardShortcut? {
        next == field ? .defaultAction : nil
    }
}

struct RecordLabel: View {
    var isEnabled = true

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isEnabled ? Color(.record) : Color(.text3))
                .frame(width: RecordingSize.buttonDot, height: RecordingSize.buttonDot)
                .accessibilityHidden(true)
            Text("Record", bundle: .module)
        }
    }
}

private struct PermissionRow<Answer: View>: View {
    let symbol: String
    let title: Text
    let note: Text
    var isRefused = false
    @ViewBuilder let answer: Answer

    var body: some View {
        HStack(spacing: Spacing.space3) {
            Image(systemName: symbol)
                .icon(15)
                .foregroundStyle(Color(.text2))
                .frame(width: 20)
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .textStyle(.strong)
                note
                    .textStyle(.small)
                    .foregroundStyle(isRefused ? Color(.dangerInk) : Color(.text2))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            answer
                .fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Spacing.space3)
        .accessibilityElement(children: .contain)
    }
}

private struct WaitingForAnswer: View {
    var body: some View {
        HStack(spacing: 6) {
            Spinner()
            Caption("Waiting for your answer…")
        }
    }
}
