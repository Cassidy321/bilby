import Foundation

public struct Recording: Codable, Hashable, Sendable {
    public static let currentFormatVersion = 1
    static let allowedDrift: TimeInterval = 0.1

    public enum Track: String, Codable, Hashable, Sendable, CaseIterable {
        case microphone
        case system
    }

    public enum StopReason: String, Codable, Hashable, Sendable {
        case user
        case lowDisk
        case interrupted
    }

    public struct Segment: Codable, Hashable, Sendable {
        public let track: Track
        public let file: String
        public let start: TimeInterval
    }

    public struct Gap: Codable, Hashable, Sendable {
        public enum Reason: String, Codable, Hashable, Sendable {
            case unavailable
            case muted
            case paused
        }

        public let track: Track
        public let start: TimeInterval
        public internal(set) var end: TimeInterval?
        public let reason: Reason

        public var isOpen: Bool {
            end == nil
        }
    }

    public let formatVersion: Int
    public let startedAt: Date
    public private(set) var stopReason: StopReason?
    public private(set) var segments: [Segment]
    public private(set) var gaps: [Gap]
    public var heardNothingFromTheCall: Bool

    private enum CodingKeys: String, CodingKey {
        case formatVersion, startedAt, stopReason, segments, gaps, heardNothingFromTheCall
    }

    public init(startedAt: Date) {
        self.formatVersion = Self.currentFormatVersion
        self.startedAt = BilbyJSON.wholeSeconds(startedAt)
        self.stopReason = nil
        self.segments = []
        self.gaps = []
        self.heardNothingFromTheCall = false
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        stopReason = try container.decodeIfPresent(StopReason.self, forKey: .stopReason)
        segments = try container.decode([Segment].self, forKey: .segments)
        gaps = try container.decode([Gap].self, forKey: .gaps)
        heardNothingFromTheCall =
            try container.decodeIfPresent(Bool.self, forKey: .heardNothingFromTheCall) ?? false
    }

    public var isReadOnly: Bool {
        formatVersion > Self.currentFormatVersion
    }

    public var hasStopped: Bool {
        stopReason != nil
    }

    public mutating func openSegment(_ track: Track, at start: TimeInterval, after end: TimeInterval? = nil)
        throws(RecordingError) -> Segment
    {
        guard !hasStopped else { throw .stopped }
        if let end, start > end, Self.jumps(from: end, to: start) { try openGap(track, .unavailable, at: end) }
        closeGap(track, at: start)
        let number = segments.count(where: { $0.track == track }) + 1
        let segment = Segment(track: track, file: "\(track.rawValue)-\(number).caf", start: start)
        segments.append(segment)
        return segment
    }

    public static func jumps(from end: TimeInterval, to start: TimeInterval) -> Bool {
        abs(start - end) > allowedDrift
    }

    public mutating func openGap(_ track: Track, _ reason: Gap.Reason, at start: TimeInterval) throws(RecordingError) {
        guard !hasStopped else { throw .stopped }
        guard !gaps.contains(where: { $0.track == track && $0.isOpen }) else { return }
        gaps.append(Gap(track: track, start: start, end: nil, reason: reason))
    }

    public mutating func pause(from start: TimeInterval, to end: TimeInterval) throws(RecordingError) {
        for track in Track.allCases {
            closeGap(track, at: start)
            try openGap(track, .paused, at: start)
            closeGap(track, at: end)
        }
    }

    public mutating func closeGap(_ track: Track, at end: TimeInterval) {
        closeGaps(at: end) { $0.track == track }
    }

    public mutating func stop(_ reason: StopReason, at end: TimeInterval) {
        closeGaps(at: end) { _ in true }
        if stopReason == nil { stopReason = reason }
    }

    private mutating func closeGaps(at end: TimeInterval, where matches: (Gap) -> Bool) {
        for index in gaps.indices where gaps[index].isOpen && matches(gaps[index]) {
            gaps[index].end = max(gaps[index].start, end)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encodeIfPresent(stopReason, forKey: .stopReason)
        try container.encode(segments, forKey: .segments)
        try container.encode(gaps, forKey: .gaps)
        if heardNothingFromTheCall { try container.encode(true, forKey: .heardNothingFromTheCall) }
    }
}

public enum RecordingError: Error, Equatable {
    case stopped
}

extension Recording.Segment {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        track = try container.decode(Recording.Track.self, forKey: .track)
        file = try container.decode(String.self, forKey: .file)
        start = try container.decode(TimeInterval.self, forKey: .start)
        guard Self.staysInItsFolder(file) else {
            throw DecodingError.dataCorruptedError(
                forKey: .file, in: container, debugDescription: "Not a file name: \(file)")
        }
    }

    static func staysInItsFolder(_ file: String) -> Bool {
        !file.isEmpty && !file.hasPrefix(".") && !file.contains("/") && !file.contains("\0")
    }
}

extension Meeting {
    public static func recorded(_ recording: Recording, title: String, id: UUID = UUID()) -> Meeting {
        Meeting(id: id, title: title, createdAt: recording.startedAt, origin: Origin(kind: .recorded))
    }

    public var needsAssembly: Bool {
        origin.kind == .recorded && duration == 0
    }

    public var awaitsAssembly: Bool {
        needsAssembly && !isReadOnly && transcription.error != .noSpeech
    }
}
