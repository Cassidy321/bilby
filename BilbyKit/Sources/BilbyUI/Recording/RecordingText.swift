import BilbyAudio
import BilbyCore
import BilbyEngines
import Foundation

enum RecordingText {
    static func title(for app: CallApp?, at date: Date) -> String {
        let time = Wording.clock(date)
        guard let app else { return localized("Recording at \(time)") }
        return app.isBrowser ? localized("Call in \(app.name) at \(time)") : localized("\(app.name) call at \(time)")
    }

    @MainActor
    static func state(of recording: OngoingRecording) -> String {
        guard !recording.isStopping else {
            return recording.stopReason == .lowDisk
                ? localized("Recording stopped: not enough space") : localized("Recording stopped")
        }
        return recording.isOpening ? localized("Starting…") : localized("Recording in progress")
    }

    @MainActor
    static func voice(in recording: OngoingRecording) -> (name: String, source: String) {
        switch recording.voice {
        case .opening:
            return (localized("Your voice"), localized("Opening the microphone…"))
        case .heard(let name, let since):
            let name = name ?? localized("Your Mac’s microphone")
            let microphone = since.map { localized("\(name) since \(Wording.clock($0))") } ?? name
            return (
                localized("Your voice"),
                recording.call == .none ? microphone : localized("\(microphone), even if you’re muted in the call")
            )
        case .lost(let since):
            return (localized("No microphone"), lostVoice(since: since, in: recording))
        case .muted(let since):
            let since = Wording.clock(since)
            let source =
                !recording.isCallRecorded
                ? localized("Since \(since)")
                : recording.call == .none
                    ? localized("Since \(since). Mac audio is still being recorded.")
                    : localized("Since \(since). The call is still being recorded.")
            return (localized("Your voice is muted"), source)
        }
    }

    @MainActor
    static func muted(in recording: OngoingRecording) -> String {
        guard recording.isCallRecorded else { return localized("Your voice is muted") }
        return recording.call == .none
            ? localized("Your voice is muted. Mac audio is still being recorded.")
            : localized("Your voice is muted. The call is still being recorded.")
    }

    static func call(
        _ call: OngoingRecording.Call, isOpening: Bool, hasHeardNothing: Bool
    ) -> (name: String, source: String) {
        switch call {
        case .unnamed where hasHeardNothing:
            (localized("The call"), localized("Nothing heard since the start"))
        case .app(let name) where hasHeardNothing:
            (localized("The call"), localized("\(name), nothing heard since the start"))
        case .none where isOpening:
            (localized("Mac audio"), localized("All the sound on your Mac, except Bilby"))
        case .none:
            (localized("Mac audio"), localized("All the sound on your Mac, except Bilby. No call in progress."))
        case .unnamed:
            (localized("The call"), localized("All the sound on your Mac, except Bilby"))
        case .app(let name):
            (localized("The call"), localized("\(name), and any other sound on your Mac except Bilby"))
        }
    }

    static func voice(through microphone: InputDevice?) -> (name: String, source: String) {
        switch microphone {
        case .missing: (localized("No microphone"), "")
        case .connected(let name): (localized("Your voice"), name ?? localized("Your Mac’s microphone"))
        case nil: (localized("Your voice"), "")
        }
    }

    static func free(_ available: Int64?) -> String {
        available.map { localized("\(Wording.size($0)) free") } ?? ""
    }

    static func disk(_ disk: OngoingRecording.Disk) -> String {
        let written = Wording.megabytes(disk.written, digits: 0...0)
        guard let available = disk.available else { return localized("\(written) MB written") }
        return localized("\(written) MB written, \(Wording.size(available)) free")
    }

    @MainActor
    static func next(_ engines: EnginesModel, call: OngoingRecording.Call) -> String {
        guard engines.isLoaded else { return "" }
        guard let engine = engines.defaultEngine, let account = engines.account(for: engine) else {
            return localized("You’ll need an engine to transcribe. The audio stays in Bilby.")
        }
        let place = AudioRoute.place(of: account)
        if engines.lacksTimes(engine) { return localized("\(engine.name) will transcribe the recording, at \(place).") }
        return call == .none
            ? localized("\(engine.name) will transcribe your voice and the Mac audio separately, at \(place).")
            : localized("\(engine.name) will transcribe your voice and the call separately, at \(place).")
    }

    @MainActor
    static func nextWhenReady(_ engines: EnginesModel) -> String {
        lacksAnEngine(engines)
            ? localized("Bilby keeps a copy. It needs an engine to be transcribed.") : next(engines, call: .unnamed)
    }

    @MainActor
    static func lacksAnEngine(_ engines: EnginesModel) -> Bool {
        engines.isLoaded && engines.defaultEngine == nil
    }

    static func notEnoughSpace(_ available: Int64) -> String {
        let hour = Int64((RecordingSpace.bytesPerSecond * 3_600 / 100_000_000).rounded()) * 100_000_000
        return localized(
            "Your Mac has \(Wording.size(available)) left. Bilby needs at least \(Wording.size(RecordingSpace.neededToStart)) to start: an hour-long call takes about \(Wording.size(hour)) while recording."
        )
    }
}

extension RecordingModel {
    var spoken: String {
        current.map { "\(RecordingText.state(of: $0)), \($0.title)" } ?? ""
    }
}
