import BilbyAudio
import BilbyStorage
import Observation

@MainActor
@Observable
final class RecordingReadiness {
    private(set) var microphone: InputDevice?
    private(set) var freeSpace: Int64?
    private let tools: RecordingTools

    init(tools: RecordingTools) {
        self.tools = tools
    }

    func followTheMicrophone() async {
        for await current in tools.microphones() where current != microphone {
            microphone = current
        }
    }

    func readFreeSpace(for store: MeetingStore) async {
        let available = OngoingRecording.Disk.shown(written: 0, available: await tools.freeSpace(store)).available
        if available != freeSpace { freeSpace = available }
    }
}
