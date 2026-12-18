import SwiftUI

struct PlaybackCommands: View {
    let playback: PlaybackModel
    let navigation: AppNavigation

    var body: some View {
        Group {
            button(.toggle, playback.isPlaying ? Text("Pause", bundle: .module) : Text("Play", bundle: .module))
            button(.back, Text("Back 5 Seconds", bundle: .module))
            button(.forward, Text("Forward 5 Seconds", bundle: .module))
            button(.previousPassage, Text("Previous Passage", bundle: .module))
            button(.nextPassage, Text("Next Passage", bundle: .module))
        }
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
