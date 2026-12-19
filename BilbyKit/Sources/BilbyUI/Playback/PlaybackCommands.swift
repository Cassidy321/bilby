import BilbyCore
import SwiftUI

struct PlaybackCommands: View {
    let playback: PlaybackModel
    let meetings: MeetingsModel
    let navigation: AppNavigation

    private var canName: Bool {
        meetings.shownMeeting.map { meetings.canName($0.id) } ?? false
    }

    private var canCorrect: Bool {
        !meetings.isCorrecting && meetings.shownMeeting.map { meetings.canCorrect($0.id) } ?? false
    }

    private var canSeeEngineText: Bool {
        guard !meetings.isCorrecting, let meeting = meetings.shownMeeting else { return false }
        return meetings.text(of: meeting.id)?.layout.hasCorrectedPlaces == true
    }

    var body: some View {
        Group {
            button(.toggle, playback.isPlaying ? Text("Pause", bundle: .module) : Text("Play", bundle: .module))
            button(.back, Text("Back 5 Seconds", bundle: .module))
            button(.forward, Text("Forward 5 Seconds", bundle: .module))
            button(.previousPassage, Text("Previous Passage", bundle: .module))
            button(.nextPassage, Text("Next Passage", bundle: .module))
        }
        Divider()
        Button {
            meetings.corrector?.correctAtPlayback()
        } label: {
            Text("Correct", bundle: .module)
        }
        .keyboardShortcut("e", modifiers: .command)
        .disabled(!canCorrect || !navigation.acceptsCommands)
        Button {
            meetings.corrector?.showEngineTextAtPlayback()
        } label: {
            Text("See the Engine’s Text", bundle: .module)
        }
        .disabled(!canSeeEngineText || !navigation.acceptsCommands)
        Button {
            meetings.voiceNamer?.openAtPlayback()
        } label: {
            Text("Name the Voice…", bundle: .module)
        }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(!canName || !navigation.acceptsCommands)
        Divider()
        Picker(selection: playback.speed) {
            ForEach(PlaybackMemory.rates, id: \.self) { Text(Wording.rate($0)).tag($0) }
        } label: {
            Text("Speed", bundle: .module)
        }
        .disabled(playback.meeting == nil)
    }

    private func button(_ command: PlaybackCommand, _ label: Text) -> some View {
        Button {
            playback.perform(command)
        } label: {
            label
        }
        .keyboardShortcut(command.shortcut)
        .disabled(!playback.can(command) || !navigation.acceptsCommands)
    }
}
