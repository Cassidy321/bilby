import BilbyAudio
import BilbyCore
import Foundation
import Observation

@MainActor
@Observable
final class OngoingRecording {
    enum Voice: Equatable {
        case opening
        case heard(microphone: String?, since: Date?)
        case lost(since: Date)
    }

    enum Call: Equatable {
        case none
        case unnamed
        case app(String)
    }

    struct Levels: Equatable {
        var voice: Double? = 0
        var call: Double? = 0

        static let stopped = Levels(voice: nil, call: nil)

        static func shown(_ level: Float?) -> Double {
            level.flatMap { EarMotion.normalized((20 * log10(Double($0)) + 60) / 50) } ?? 0
        }
    }

    struct Disk: Equatable {
        var written: Int64 = 0
        var available: Int64?
    }

    let id = UUID()
    let startedAt: Date
    private(set) var title: String
    private(set) var stopReason: Recording.StopReason?
    private(set) var seconds = 0
    private(set) var levels = Levels()
    private(set) var voice = Voice.opening
    private(set) var call = Call.none
    private(set) var disk = Disk()
    private(set) var alerts: [RecordingAlert] = []
    @ObservationIgnored private var areSpeakersAccepted = false
    @ObservationIgnored private var wasCallHeard = false
    @ObservationIgnored private var duration: TimeInterval = 0

    init(startedAt: Date) {
        self.startedAt = startedAt
        title = RecordingText.title(for: nil, at: startedAt)
    }

    var isOpening: Bool { voice == .opening }

    var isStopping: Bool { stopReason != nil }

    var alert: RecordingAlert? { alerts.first }

    var hasHeardNothing: Bool { alerts.contains(.nothingHeard) }

    var meeting: Meeting {
        Meeting(id: id, title: title, createdAt: startedAt, origin: Origin(kind: .recorded), duration: duration)
    }

    func name(after app: CallApp) {
        title = RecordingText.title(for: app, at: startedAt)
    }

    func stop(_ reason: Recording.StopReason) {
        stopReason = reason
        levels = .stopped
        alerts = []
    }

    func dismissSpeakers() {
        areSpeakersAccepted = true
        alerts.removeAll { $0.kind == .speakers }
    }

    func show(_ status: CallStatus) {
        duration = status.duration
        seconds = Int(status.duration)
        guard status.phase == .recording, !isStopping else { return }
        voice = voice(in: status)
        call = status.callApp.map { .app($0.name) } ?? (status.isInCall ? .unnamed : .none)
        disk = Disk(written: status.bytesWritten, available: status.availableCapacity)
        if let level = status.callLevel, level > 0 { wasCallHeard = true }
        alerts = RecordingAlert.worstFirst(in: status, from: clockStart, wasCallHeard: wasCallHeard)
            .filter { !areSpeakersAccepted || $0.kind != .speakers }
        let voice = if case .lost = voice { Double?.none } else { Levels.shown(status.microphoneLevel) }
        levels = Levels(voice: voice, call: Levels.shown(status.callLevel))
    }

    private var clockStart: Date { BilbyJSON.wholeSeconds(startedAt) }

    private func voice(in status: CallStatus) -> Voice {
        switch status.microphone {
        case .recording:
            .heard(
                microphone: status.microphoneName,
                since: status.alerts.lazy.compactMap(\.newMicrophone).first.map {
                    clockStart.addingTimeInterval($0.since)
                })
        case .lost(let since): .lost(since: clockStart.addingTimeInterval(since))
        case .starting, .interrupted, .muted, .stopped: voice
        }
    }
}
