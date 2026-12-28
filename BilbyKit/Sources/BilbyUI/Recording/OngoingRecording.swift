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
        case lost(since: Date?)
        case muted(since: Date)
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
            level.flatMap { SoundLevel.normalized((20 * log10(Double($0)) + 60) / 50) } ?? 0
        }
    }

    struct Disk: Equatable {
        var written: Int64 = 0
        var available: Int64?

        static func shown(written: Int64, available: Int64?) -> Disk {
            Disk(written: wholeMegabytes(written), available: available.map(shownSize))
        }

        private static func wholeMegabytes(_ bytes: Int64) -> Int64 {
            Int64((Double(bytes) / 1_000_000).rounded(.toNearestOrEven)) * 1_000_000
        }

        private static func shownSize(_ bytes: Int64) -> Int64 {
            guard bytes >= 1_000_000_000 else { return min(wholeMegabytes(bytes), 999_999_999) }
            let step: Int64 = bytes < 10_000_000_000 ? 100_000_000 : 1_000_000_000
            return bytes / step * step
        }
    }

    let id = UUID()
    let startedAt: Date
    private(set) var title: String
    private(set) var stopReason: Recording.StopReason?
    private(set) var seconds = 0
    private(set) var levels = Levels()
    private(set) var wave = WaveHistory()
    private(set) var isOpening = true
    private(set) var call = Call.none
    private(set) var disk = Disk()
    private(set) var isCallRecorded = false
    private var microphone = Voice.opening
    private var mutedSince: Date?
    private var reportedAlerts: [RecordingAlert] = []
    @ObservationIgnored private var wasCallHeard = false
    @ObservationIgnored private var awaitsVoice = false
    @ObservationIgnored private var duration: TimeInterval = 0

    init(startedAt: Date) {
        self.startedAt = startedAt
        title = RecordingText.title(for: nil, at: startedAt)
    }

    var isStopping: Bool { stopReason != nil }

    var isMuted: Bool { mutedSince != nil }

    var voice: Voice { mutedSince.map(Voice.muted) ?? microphone }

    var isVoiceLost: Bool {
        if case .lost = voice { true } else { false }
    }

    var alerts: [RecordingAlert] {
        isMuted ? reportedAlerts.filter { !$0.kind.isAboutTheVoice } : reportedAlerts
    }

    var alert: RecordingAlert? { alerts.first }

    var cardAlert: RecordingAlert? { alerts.first { $0.kind != .voiceLost } }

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
        wave.stop(at: .now)
        isCallRecorded = false
        reportedAlerts = []
    }

    func mute() {
        mutedSince = clockStart.addingTimeInterval(duration)
        awaitsVoice = false
        showLevels(Levels(voice: nil, call: levels.call))
    }

    func unmute() {
        mutedSince = nil
        awaitsVoice = true
        showLevels(Levels(voice: 0, call: levels.call))
    }

    func show(_ status: CallStatus) {
        duration = status.duration
        seconds = Int(status.duration)
        guard status.phase == .recording, !isStopping else { return }
        microphone = microphone(in: status)
        call = status.callApp.map { .app($0.name) } ?? (status.isInCall ? .unnamed : .none)
        disk = .shown(written: status.bytesWritten, available: status.availableCapacity)
        if let level = status.callLevel, level > 0 { wasCallHeard = true }
        isCallRecorded = wasCallHeard && status.callLevel != nil
        isOpening = isOpening && (voice == .opening || isMuted && status.callLevel == nil)
        reportedAlerts = RecordingAlert.worstFirst(in: status, from: clockStart)
        showLevels(
            Levels(
                voice: isMuted || isVoiceLost ? nil : Levels.shown(status.microphoneLevel),
                call: Levels.shown(status.callLevel)))
    }

    private func showLevels(_ next: Levels) {
        levels = next
        wave.record(voice: next.voice, call: next.call, at: .now)
    }

    func voiceCameBack(in status: CallStatus) -> Bool {
        guard awaitsVoice, status.microphone == .recording else { return false }
        awaitsVoice = false
        return true
    }

    private var clockStart: Date { BilbyJSON.wholeSeconds(startedAt) }

    private func microphone(in status: CallStatus) -> Voice {
        switch status.microphone {
        case .recording: heard(in: status)
        case .muted: status.microphoneName == nil ? microphone : heard(in: status)
        case .lost(let since): .lost(since: since > 0 ? clockStart.addingTimeInterval(since) : nil)
        case .starting, .interrupted, .stopped: microphone
        }
    }

    private func heard(in status: CallStatus) -> Voice {
        let change = status.alerts.lazy.compactMap(\.newMicrophone).first { $0.to == status.microphoneName }
        return .heard(
            microphone: status.microphoneName, since: change.map { clockStart.addingTimeInterval($0.since) })
    }
}
