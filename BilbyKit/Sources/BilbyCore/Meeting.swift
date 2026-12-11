import Foundation

public struct Meeting: Codable, Hashable, Identifiable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var origin: Origin
    public var duration: TimeInterval
    public var transcription: TranscriptionStatus

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date,
        origin: Origin,
        duration: TimeInterval = 0,
        transcription: TranscriptionStatus = TranscriptionStatus(state: .none)
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.id = id
        self.title = title
        self.createdAt = BilbyJSON.wholeSeconds(createdAt)
        self.origin = origin
        self.duration = duration
        self.transcription = transcription
    }

    public var isReadOnly: Bool {
        formatVersion > Self.currentFormatVersion
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(origin, forKey: .origin)
        try container.encode(duration, forKey: .duration)
        try container.encode(transcription, forKey: .transcription)
    }
}

public struct Origin: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case imported
        case recorded
    }

    public var kind: Kind
    public var fileName: String?

    public init(kind: Kind, fileName: String? = nil) {
        self.kind = kind
        self.fileName = fileName
    }

    public static func imported(_ fileName: String) -> Origin {
        Origin(kind: .imported, fileName: fileName)
    }
}

public struct TranscriptionStatus: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case none
        case queued
        case running
        case done
        case failed
    }

    public var state: State
    public var error: TranscriptionFailure?
    public var engineID: UUID?

    public init(state: State, error: TranscriptionFailure? = nil, engineID: UUID? = nil) {
        self.state = state
        self.error = error
        self.engineID = engineID
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case error
        case engineID = "engineId"
    }
}

public enum TranscriptionFailure: String, Codable, Hashable, Sendable {
    case offline
    case server
    case rateLimited
    case unauthorized
    case tooLarge
    case rejected
    case unreadable
    case local
}
