import AppKit
import BilbyCore
import BilbyEngines
import SwiftUI

public struct BilbyCommands: Commands {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let playback: PlaybackModel
    let navigation: AppNavigation
    let updates: UpdateModel

    private var engines: EnginesModel { meetings.engines }

    public init(
        meetings: MeetingsModel, recording: RecordingModel, playback: PlaybackModel, navigation: AppNavigation,
        updates: UpdateModel
    ) {
        self.meetings = meetings
        self.recording = recording
        self.playback = playback
        self.navigation = navigation
        self.updates = updates
    }

    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            CheckForUpdatesCommand(navigation: navigation, updates: updates)
        }
        CommandGroup(replacing: .appSettings) {
            SettingsCommand(navigation: navigation)
        }
        CommandGroup(after: .newItem) {
            RecordCommand(recording: recording, navigation: navigation)
            ImportCommand(navigation: navigation)
        }
        CommandMenu(Text("Meeting", bundle: .module)) {
            MeetingCommands(meetings: meetings, recording: recording, navigation: navigation)
        }
        CommandMenu(Text("Playback", bundle: .module)) {
            PlaybackCommands(playback: playback, meetings: meetings, navigation: navigation)
        }
        CommandGroup(before: .sidebar) {
            SettingsTabCommands(navigation: navigation)
            RecentlyDeletedCommand(meetings: meetings, navigation: navigation)
        }
        CommandMenu(Text("Engine", bundle: .module)) {
            EngineCommands(engines: engines, navigation: navigation)
        }
    }
}

private struct SettingsCommand: View {
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            navigation.openSettings()
            openWindow(id: "main")
        } label: {
            Text("Settings…", bundle: .module)
        }
        .keyboardShortcut(",")
        .disabled(navigation.dialog != nil)
    }
}

private struct CheckForUpdatesCommand: View {
    let navigation: AppNavigation
    let updates: UpdateModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            navigation.openSettings(.general)
            openWindow(id: "main")
            updates.check()
        } label: {
            Text("Check for Updates…", bundle: .module)
        }
        .disabled(navigation.dialog != nil)
    }
}

private struct RecordCommand: View {
    let recording: RecordingModel
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            guard navigation.acceptsCommands, !NSApp.currentEvent.isKeyRepeat else { return }
            openWindow(id: "main")
            recording.record()
        } label: {
            recording.current == nil ? Text("Record", bundle: .module) : Text("Show Recording", bundle: .module)
        }
        .keyboardShortcut("n")
        .disabled(!navigation.acceptsCommands)
    }
}

private struct ImportCommand: View {
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: "main")
            navigation.chooseFiles()
        } label: {
            Text("Import…", bundle: .module)
        }
        .keyboardShortcut("o")
        .disabled(!navigation.isMainWindowFree)
    }
}

private struct MeetingCommands: View {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    private var actions: [StatusCard.Action] {
        guard let meeting else { return [] }
        if let job = meetings.jobs[meeting.id] { return [meetings.action(during: job)].compactMap { $0 } }
        return meetings.card(for: meeting, now: .now)?.actions ?? []
    }

    var body: some View {
        let actions = actions
        let start = actions.first(where: \.starts)
        let cancel = actions.first(where: \.cancels)
        Button {
            run(start)
        } label: {
            Text(start?.title ?? localized("Transcribe"))
        }
        .keyboardShortcut("r")
        .disabled(start == nil)
        Button {
            guard navigation.acceptsCommands, !NSApp.currentEvent.isKeyRepeat else { return }
            if recording.isShown { openWindow(id: "main") }
            recording.stop { run(cancel) }
        } label: {
            recording.isShown
                ? Text("Stop Recording", bundle: .module)
                : cancel == .cancelImport
                    ? Text("Cancel Import", bundle: .module) : Text("Cancel Transcription", bundle: .module)
        }
        .keyboardShortcut(".")
        .disabled(recording.isShown ? !navigation.acceptsCommands || !recording.canStop : cancel == nil)
        if recording.canStop, !recording.isShown {
            Button(action: recording.stop) { Text("Stop Recording", bundle: .module) }
                .disabled(!navigation.acceptsCommands)
        }
        MuteCommand(recording: recording)
        ForEach([StatusCard.Action.changeKey, .editEngine], id: \.self) { repair in
            Button {
                run(repair)
            } label: {
                Text(repair.title)
            }
            .disabled(!actions.contains(repair))
        }
        Button {
            guard let meeting, !NSApp.currentEvent.isKeyRepeat else { return }
            meetings.retranscribe(meeting.id, navigation: navigation)
        } label: {
            Text("Transcribe Again", bundle: .module)
        }
        .disabled(meeting.map(meetings.canRetranscribe) != true)
        Divider()
        Button {
            if let meeting { meetings.copyTranscript(of: meeting.id) }
        } label: {
            Text("Copy Transcript", bundle: .module)
        }
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .disabled(meeting.flatMap { meetings.text(of: $0.id) } == nil)
        Button {
            if let meeting { meetings.showInFinder(meeting.id) }
        } label: {
            Text("Show in Finder", bundle: .module)
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(meeting == nil || meeting.map { meetings.jobs[$0.id]?.isImporting == true } == true)
        Divider()
        Button {
            if let meeting { meetings.startRenaming(meeting.id) }
        } label: {
            Text("Rename", bundle: .module)
        }
        .disabled(meetings.renamingID != nil || meeting.map(meetings.canRename) != true)
        Button {
            if let deleted { meetings.putBack(deleted.id) }
        } label: {
            Text("Recover", bundle: .module)
        }
        .disabled(deleted == nil)
        Button {
            guard !NSApp.currentEvent.isKeyRepeat else { return }
            if let deleted {
                navigation.confirmErasing([deleted.id])
            } else if let meeting {
                meetings.moveToTrash(meeting.id)
            }
        } label: {
            deleted == nil ? Text("Delete", bundle: .module) : Text("Delete Forever", bundle: .module)
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(
            meetings.renamingID != nil || meetings.isNamingVoice || meetings.isCorrecting
                || deleted == nil && meeting == nil)
    }

    private var shown: Meeting? {
        navigation.isMainWindowFree ? meetings.shownMeeting : nil
    }

    private var meeting: Meeting? {
        shown?.isDeleted == false ? shown : nil
    }

    private var deleted: Meeting? {
        shown?.isDeleted == true ? shown : nil
    }

    private func run(_ action: StatusCard.Action?) {
        guard let action, let id = meeting?.id, !NSApp.currentEvent.isKeyRepeat else { return }
        meetings.perform(action, on: id, navigation: navigation)
    }
}

private struct MuteCommand: View {
    let recording: RecordingModel

    var body: some View {
        Button {
            if !NSApp.currentEvent.isKeyRepeat { recording.toggleMute() }
        } label: {
            recording.current?.isMuted == true
                ? Text("Unmute My Voice", bundle: .module) : Text("Mute My Voice", bundle: .module)
        }
        .keyboardShortcut("m", modifiers: [.command, .shift])
        .disabled(!recording.canMute)
    }
}

private struct SettingsTabCommands: View {
    let navigation: AppNavigation

    var body: some View {
        Group {
            Button {
                navigation.openSettings(.general)
            } label: {
                Text("General Settings", bundle: .module)
            }
            .keyboardShortcut("1")
            Button {
                navigation.openSettings(.engines)
            } label: {
                Text("Engine Settings", bundle: .module)
            }
            .keyboardShortcut("2")
        }
        .disabled(navigation.settings == nil || navigation.dialog != nil)
        Divider()
    }
}

private struct RecentlyDeletedCommand: View {
    let meetings: MeetingsModel
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle(
            isOn: Binding {
                meetings.section == .recentlyDeleted
            } set: { _ in
                openWindow(id: "main")
                meetings.toggleRecentlyDeleted(focusingList: true)
            }
        ) {
            Text("Recently Deleted", bundle: .module)
        }
        .disabled(!navigation.acceptsCommands || !meetings.hasRecentlyDeleted)
        Divider()
    }
}

private struct EngineCommands: View {
    let engines: EnginesModel
    let navigation: AppNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let target = engines.engineToTest(in: navigation)
        Button {
            navigation.addEngine()
            openWindow(id: "main")
        } label: {
            Text("Add an Engine…", bundle: .module)
        }
        .disabled(navigation.dialog != nil || engines.settings.isReadOnly)
        Button {
            if let target { engines.test(target) }
        } label: {
            Text("Test", bundle: .module)
        }
        .keyboardShortcut("t")
        .disabled(target == nil)
        Divider()
        Button {
            navigation.openSettings(.engines)
            openWindow(id: "main")
        } label: {
            Text("Manage Engines…", bundle: .module)
        }
        .disabled(navigation.dialog != nil)
    }
}

extension EnginesModel {
    func engineToTest(in navigation: AppNavigation) -> Engine? {
        guard navigation.dialog == nil else { return nil }
        let engine = navigation.settings == .engines ? selectedEngine : defaultEngine
        return engine.flatMap { testing.contains($0.id) ? nil : $0 }
    }
}
