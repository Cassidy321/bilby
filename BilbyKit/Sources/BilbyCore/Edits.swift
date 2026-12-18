import Foundation

public struct VoiceLabel: Hashable, Sendable {
    public static let microphone = VoiceLabel(track: .microphone, speaker: nil)

    public let track: Recording.Track?
    public let speaker: String?

    public init(track: Recording.Track?, speaker: String?) {
        self.track = track
        self.speaker = speaker
    }

    public init?(of segment: Segment) {
        if segment.track == .microphone {
            self = .microphone
        } else if segment.speaker != nil || segment.track == .system {
            self.init(track: segment.track, speaker: segment.speaker)
        } else {
            return nil
        }
    }
}

public struct Edits: Codable, Hashable, Sendable {
    public static let currentFormatVersion = 1

    public struct Voice: Codable, Hashable, Sendable {
        public var id: Int
        public var track: Recording.Track?
        public var speaker: String?
        public var name: String?
        public var sameAs: Int?

        public init(
            id: Int, track: Recording.Track? = nil, speaker: String? = nil, name: String? = nil, sameAs: Int? = nil
        ) {
            self.id = id
            self.track = track
            self.speaker = speaker
            self.name = name
            self.sameAs = sameAs
        }

        public var label: VoiceLabel? {
            track == nil && speaker == nil ? nil : VoiceLabel(track: track, speaker: speaker)
        }
    }

    public struct SegmentEdit: Codable, Hashable, Sendable {
        public var index: Int
        public var text: String?
        public var voice: Int?

        public init(index: Int, text: String? = nil, voice: Int? = nil) {
            self.index = index
            self.text = text
            self.voice = voice
        }
    }

    public let formatVersion: Int
    public var transcriptCreatedAt: Date
    public var voices: [Voice]
    public var segments: [SegmentEdit]

    public init(transcriptCreatedAt: Date, voices: [Voice] = [], segments: [SegmentEdit] = []) {
        formatVersion = Self.currentFormatVersion
        self.transcriptCreatedAt = BilbyJSON.wholeSeconds(transcriptCreatedAt)
        self.voices = voices
        self.segments = segments
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try container.encode(transcriptCreatedAt, forKey: .transcriptCreatedAt)
        try container.encode(voices, forKey: .voices)
        try container.encode(segments, forKey: .segments)
    }

    public func fits(_ transcript: Transcript) -> Bool {
        guard BilbyJSON.wholeSeconds(transcriptCreatedAt) == BilbyJSON.wholeSeconds(transcript.createdAt) else {
            return false
        }
        let labels = Set(transcript.segments.compactMap(VoiceLabel.init(of:)))
        var ids = Set<Int>()
        var named = Set<VoiceLabel>()
        for voice in voices {
            guard ids.insert(voice.id).inserted, voice.name.map({ Self.cleaned($0) == $0 }) != false else {
                return false
            }
            if let label = voice.label, !labels.contains(label) || !named.insert(label).inserted { return false }
        }
        let byID = Dictionary(uniqueKeysWithValues: voices.map { ($0.id, $0) })
        for voice in voices {
            guard let target = voice.sameAs else { continue }
            guard target != voice.id, let root = byID[target], root.sameAs == nil else { return false }
        }
        var indexes = Set<Int>()
        for segment in segments {
            guard transcript.segments.indices.contains(segment.index), indexes.insert(segment.index).inserted else {
                return false
            }
            if let voice = segment.voice, byID[voice] == nil { return false }
        }
        return true
    }

    public func name(of label: VoiceLabel) -> String? {
        root(of: label).flatMap(\.name)
    }

    public var names: [String] {
        var seen = Set<String>()
        return voices.compactMap(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    public var losesNamesWhenTranscribedAgain: Bool {
        voices.contains { $0.name != nil && $0.label != .microphone }
    }

    public func naming(_ label: VoiceLabel, _ typed: String?) -> Edits {
        var edits = self
        let name = Self.cleaned(typed)
        let target = root(of: label)
        if let index = edits.voices.firstIndex(where: { $0.id == target?.id }) {
            edits.voices[index].name = name
            edits.dropIfUnused(edits.voices[index].id)
        } else if let name {
            let id = (voices.map(\.id).max() ?? 0) + 1
            edits.voices.append(Voice(id: id, track: label.track, speaker: label.speaker, name: name))
        }
        return edits
    }

    public func carried(to transcript: Transcript) -> Edits {
        let carried = Edits(transcriptCreatedAt: transcript.createdAt)
        guard transcript.timing != .none, transcript.tracks.contains(.microphone),
            let name = name(of: .microphone)
        else { return carried }
        return carried.naming(.microphone, name)
    }

    public static func cleaned(_ typed: String?) -> String? {
        let name = typed?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name?.isEmpty == false ? name : nil
    }

    private func root(of label: VoiceLabel) -> Voice? {
        guard let voice = voices.first(where: { $0.label == label }) else { return nil }
        return voice.sameAs.flatMap { target in voices.first { $0.id == target } } ?? voice
    }

    private mutating func dropIfUnused(_ id: Int) {
        guard let voice = voices.first(where: { $0.id == id }), voice.name == nil, voice.sameAs == nil,
            !voices.contains(where: { $0.sameAs == id }), !segments.contains(where: { $0.voice == id })
        else { return }
        voices.removeAll { $0.id == id }
    }
}
