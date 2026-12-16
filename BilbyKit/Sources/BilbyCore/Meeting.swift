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
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date,
        origin: Origin,
        duration: TimeInterval = 0,
        transcription: TranscriptionStatus = TranscriptionStatus(state: .none),
        deletedAt: Date? = nil
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.id = id
        self.title = title
        self.createdAt = BilbyJSON.wholeSeconds(createdAt)
        self.origin = origin
        self.duration = duration
        self.transcription = transcription
        self.deletedAt = deletedAt.map(BilbyJSON.wholeSeconds)
    }

    public var isReadOnly: Bool {
        formatVersion > Self.currentFormatVersion
    }

    public var isDeleted: Bool {
        deletedAt != nil
    }

    public static func newestFirst(_ lhs: Meeting, _ rhs: Meeting) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        switch lhs.title.localizedStandardCompare(rhs.title) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public static func lastDeletedFirst(_ lhs: Meeting, _ rhs: Meeting) -> Bool {
        let left = lhs.deletedAt ?? .distantPast
        let right = rhs.deletedAt ?? .distantPast
        return left != right ? left > right : newestFirst(lhs, rhs)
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
        try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
    }
}

public struct Origin: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case imported
        case recorded
    }

    public var kind: Kind
    public var fileName: String?
    public var fileSize: Int64?

    public init(kind: Kind, fileName: String? = nil, fileSize: Int64? = nil) {
        self.kind = kind
        self.fileName = fileName
        self.fileSize = fileSize
    }

    public static func imported(_ fileName: String, size: Int64? = nil) -> Origin {
        Origin(kind: .imported, fileName: fileName, fileSize: size)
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
    public var httpStatus: Int?
    public var engineID: UUID?
    public var result: TranscriptionResult?

    public init(
        state: State,
        error: TranscriptionFailure? = nil,
        httpStatus: Int? = nil,
        engineID: UUID? = nil,
        result: TranscriptionResult? = nil
    ) {
        self.state = state
        self.error = error
        self.httpStatus = httpStatus
        self.engineID = engineID
        self.result = result
    }

    public var isInterrupted: Bool {
        state == .queued || state == .running
    }

    public func replaced(by next: TranscriptionStatus) -> TranscriptionStatus {
        guard next.result == nil, let result else { return next }
        guard next.state == .none else {
            var kept = next
            kept.result = result
            return kept
        }
        return state == .done ? self : TranscriptionStatus(state: .done, engineID: engineID, result: result)
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case error
        case httpStatus
        case engineID = "engineId"
        case result
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(State.self, forKey: .state)
        error = try? container.decodeIfPresent(TranscriptionFailure.self, forKey: .error)
        httpStatus = try? container.decodeIfPresent(Int.self, forKey: .httpStatus)
        engineID = try container.decodeIfPresent(UUID.self, forKey: .engineID)
        result = try? container.decodeIfPresent(TranscriptionResult.self, forKey: .result)
    }
}

public struct TranscriptionResult: Codable, Hashable, Sendable {
    public var engine: EngineReference
    public var timing: Timing
    public var voices: Int?
    public var finishedAt: Date
    public var elapsed: TimeInterval

    public init(
        engine: EngineReference, timing: Timing, voices: Int? = nil, finishedAt: Date, elapsed: TimeInterval
    ) {
        self.engine = engine
        self.timing = timing
        self.voices = voices
        self.finishedAt = BilbyJSON.wholeSeconds(finishedAt)
        self.elapsed = elapsed
    }
}

public enum TranscriptionFailure: String, Codable, Hashable, Sendable {
    case offline
    case timedOut
    case server
    case rateLimited
    case unauthorized
    case tooLarge
    case rejected
    case unreadable
    case local
    case audioUnreadable
    case alreadyRunning
    case noSpeech
}
