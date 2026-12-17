import BilbyAudio
import Foundation

enum RecordingAlert: Equatable {
    enum Kind: Comparable {
        case voiceLost
        case nothingHeard
        case lowDisk
        case speakers
        case microphoneChanged

        var isSerious: Bool { self <= .lowDisk }

        var quietTime: TimeInterval { self == .lowDisk ? 600 : 60 }
    }

    static let changeIsShownFor: TimeInterval = 60

    case voiceLost(since: Date, callIsRecorded: Bool)
    case nothingHeard
    case lowDisk(available: Int64, minutesLeft: Int)
    case speakers
    case microphoneChanged(at: Date, interruption: TimeInterval, from: String, to: String)
    case microphoneCut(at: Date, interruption: TimeInterval)

    private init?(_ alert: CallAlert, in status: CallStatus, from start: Date, wasCallHeard: Bool) {
        switch alert {
        case .microphoneLost(let since):
            self = .voiceLost(
                since: start.addingTimeInterval(since),
                callIsRecorded: wasCallHeard && status.callLevel != nil)
        case .heardNothingFromTheCall:
            self = .nothingHeard
        case .lowDisk(let available, let recordingLeft):
            self = .lowDisk(available: available, minutesLeft: Int(recordingLeft / 60))
        case .builtInSpeakers:
            guard status.isInCall else { return nil }
            self = .speakers
        case .microphoneChanged(let at, let interruption, let from, _):
            guard from != nil, status.microphone == .recording,
                status.duration < at + interruption + Self.changeIsShownFor
            else { return nil }
            if let new = alert.newMicrophone {
                self = .microphoneChanged(
                    at: start.addingTimeInterval(new.since), interruption: interruption, from: new.from, to: new.to)
            } else {
                self = .microphoneCut(at: start.addingTimeInterval(at), interruption: interruption)
            }
        }
    }

    static func worstFirst(in status: CallStatus, from start: Date, wasCallHeard: Bool) -> [RecordingAlert] {
        status.alerts.compactMap { RecordingAlert($0, in: status, from: start, wasCallHeard: wasCallHeard) }
            .sorted { $0.kind < $1.kind }
    }

    var kind: Kind {
        switch self {
        case .voiceLost: .voiceLost
        case .nothingHeard: .nothingHeard
        case .lowDisk: .lowDisk
        case .speakers: .speakers
        case .microphoneChanged, .microphoneCut: .microphoneChanged
        }
    }

    var badge: StatusBadge? {
        switch kind {
        case .voiceLost: .failure
        case .nothingHeard, .lowDisk, .speakers: .warning
        case .microphoneChanged: nil
        }
    }
}

extension CallAlert {
    var newMicrophone: (from: String, to: String, since: TimeInterval)? {
        guard case .microphoneChanged(let at, let interruption, let from?, let to?) = self, from != to
        else { return nil }
        return (from, to, at + interruption)
    }
}

struct AlertEpisodes {
    private var told: Set<RecordingAlert.Kind> = []
    private var toldAt: [RecordingAlert.Kind: TimeInterval] = [:]

    mutating func starting(in alerts: [RecordingAlert], at time: TimeInterval) -> [RecordingAlert] {
        told.formIntersection(alerts.map(\.kind))
        let new = alerts.filter { alert in
            !told.contains(alert.kind) && toldAt[alert.kind].map { time - $0 >= alert.kind.quietTime } ?? true
        }
        for alert in new {
            told.insert(alert.kind)
            toldAt[alert.kind] = time
        }
        return new
    }
}
