import Foundation

public struct Transcript: Codable, Hashable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let createdAt: Date
    public var engine: EngineReference
    public var language: String?
    public var timing: Timing
    public var segments: [Segment]

    public init(
        createdAt: Date,
        engine: EngineReference,
        language: String? = nil,
        timing: Timing,
        segments: [Segment]
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.createdAt = BilbyJSON.wholeSeconds(createdAt)
        self.engine = engine
        self.language = language
        self.timing = timing
        self.segments = segments
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(engine, forKey: .engine)
        try container.encodeIfPresent(language, forKey: .language)
        try container.encode(timing, forKey: .timing)
        try container.encode(segments, forKey: .segments)
    }

    public var tracks: Set<Recording.Track> {
        Set(segments.compactMap(\.track))
    }

    public var voices: Int? {
        let tracks = tracks
        let labels = Set(segments.filter { $0.track != .microphone }.compactMap(\.speaker))
        let others = tracks.contains(.system) ? max(1, labels.count) : labels.count
        let voices = others + (tracks.contains(.microphone) ? 1 : 0)
        return voices == 0 ? nil : voices
    }

    public var text: String {
        segments.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }
}

public struct EngineReference: Codable, Hashable, Sendable {
    public var name: String
    public var baseURL: URL
    public var model: String

    public init(name: String, baseURL: URL, model: String) {
        self.name = name
        self.baseURL = baseURL
        self.model = model
    }
}

public enum Timing: String, Codable, Hashable, Sendable, Comparable {
    case word
    case segment
    case none

    private var rank: Int {
        switch self {
        case .none: 0
        case .segment: 1
        case .word: 2
        }
    }

    public static func < (lhs: Timing, rhs: Timing) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct Segment: Codable, Hashable, Sendable {
    public var start: TimeInterval?
    public var end: TimeInterval?
    public var track: Recording.Track?
    public var speaker: String?
    public var text: String
    public var words: [Word]?

    public init(
        start: TimeInterval? = nil,
        end: TimeInterval? = nil,
        track: Recording.Track? = nil,
        speaker: String? = nil,
        text: String,
        words: [Word]? = nil
    ) {
        self.start = start
        self.end = end
        self.track = track
        self.speaker = speaker
        self.text = text
        self.words = words
    }
}

public struct Word: Codable, Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}
