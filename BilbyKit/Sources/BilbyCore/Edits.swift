import Foundation

public struct VoiceLabel: Hashable, Sendable {
    public static let microphone = VoiceLabel(track: .microphone, speaker: nil)

    public let track: Recording.Track?
    public let speaker: String?
    public let added: Int?

    public init(track: Recording.Track?, speaker: String?) {
        self.track = track
        self.speaker = speaker
        added = nil
    }

    public init(added id: Int) {
        track = nil
        speaker = nil
        added = id
    }

    public var isAdded: Bool { added != nil }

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

        public var label: VoiceLabel {
            track == nil && speaker == nil ? VoiceLabel(added: id) : VoiceLabel(track: track, speaker: speaker)
        }

        public var isAdded: Bool { label.isAdded }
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
            if !voice.isAdded, !labels.contains(voice.label) || !named.insert(voice.label).inserted { return false }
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
        return voices.filter { $0.sameAs == nil }.compactMap(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    public var losesNamesWhenTranscribedAgain: Bool {
        voices.contains { ($0.name != nil || $0.sameAs != nil) && $0.label != .microphone }
    }

    public var hasCorrections: Bool {
        segments.contains { $0.text != nil || $0.voice != nil }
    }

    public var losesWorkWhenTranscribedAgain: Bool {
        losesNamesWhenTranscribedAgain || hasCorrections
    }

    public var corrections: [Int: String] {
        Dictionary(segments.compactMap { segment in segment.text.map { (segment.index, $0) } }) { first, _ in first }
    }

    public var givenVoices: [Int: VoiceLabel] {
        let labels = Dictionary(uniqueKeysWithValues: voices.map { ($0.id, $0.label) })
        return Dictionary(
            segments.compactMap { segment in segment.voice.flatMap { labels[$0] }.map { (segment.index, $0) } }
        ) { first, _ in first }
    }

    public var addedLabels: [VoiceLabel] {
        voices.filter(\.isAdded).sorted { $0.id < $1.id }.map(\.label)
    }

    public func voice(of index: Int, in transcript: Transcript) -> VoiceLabel? {
        if let id = segments.first(where: { $0.index == index })?.voice,
            let voice = voices.first(where: { $0.id == id })
        {
            return voice.label
        }
        return transcript.segments.indices.contains(index) ? VoiceLabel(of: transcript.segments[index]) : nil
    }

    public func addingVoice() -> (edits: Edits, label: VoiceLabel) {
        var edits = self
        let id = (voices.map(\.id).max() ?? 0) + 1
        edits.voices.append(Voice(id: id))
        return (edits, VoiceLabel(added: id))
    }

    public func giving(_ indexes: [Int], of transcript: Transcript, to target: VoiceLabel) -> Edits {
        var edits = self
        let group = root(of: target)?.label ?? target
        var targetID: Int?
        for index in Set(indexes).sorted() where transcript.segments.indices.contains(index) {
            let own = VoiceLabel(of: transcript.segments[index])
            let isOwn = own.map { (root(of: $0)?.label ?? $0) == group } ?? false
            let voice: Int?
            if isOwn {
                voice = nil
            } else if let targetID {
                voice = targetID
            } else {
                targetID = edits.entry(for: target)
                voice = targetID
            }
            if let place = edits.segments.firstIndex(where: { $0.index == index }) {
                edits.segments[place].voice = voice
                if voice == nil, edits.segments[place].text == nil { edits.segments.remove(at: place) }
            } else if let voice {
                edits.segments.append(SegmentEdit(index: index, voice: voice))
            }
        }
        edits.segments.sort { $0.index < $1.index }
        for id in edits.voices.map(\.id) { edits.dropIfSilent(id) }
        return edits
    }

    public func correcting(_ index: Int, to text: String?) -> Edits {
        var edits = self
        if let place = edits.segments.firstIndex(where: { $0.index == index }) {
            edits.segments[place].text = text
            if text == nil, edits.segments[place].voice == nil { edits.segments.remove(at: place) }
        } else if let text {
            edits.segments.append(SegmentEdit(index: index, text: text))
            edits.segments.sort { $0.index < $1.index }
        }
        return edits
    }

    public func rootLabel(of label: VoiceLabel) -> VoiceLabel? {
        root(of: label)?.label
    }

    public func joinedLabels(to label: VoiceLabel) -> [VoiceLabel] {
        guard let root = root(of: label) else { return [] }
        return voices.filter { $0.sameAs == root.id }.map(\.label)
    }

    public func ownName(of label: VoiceLabel) -> String? {
        voices.first { $0.label == label }?.name
    }

    public func joining(_ label: VoiceLabel, to target: VoiceLabel) -> Edits {
        var edits = self
        let group = edits.rootID(of: edits.entry(for: label))
        let twin = edits.rootID(of: edits.entry(for: target))
        guard group != twin else { return self }
        let keepsGroup = edits.voices.first { $0.id == group }?.label == .microphone
        let (keep, drop) = keepsGroup ? (group, twin) : (twin, group)
        if keepsGroup, let name = edits.voices.first(where: { $0.id == twin })?.name,
            let index = edits.voices.firstIndex(where: { $0.id == keep })
        {
            edits.voices[index].name = name
        }
        for index in edits.voices.indices where edits.voices[index].sameAs == drop || edits.voices[index].id == drop {
            edits.voices[index].sameAs = keep
        }
        return edits
    }

    public func separating(_ label: VoiceLabel) -> Edits {
        var edits = self
        guard let index = edits.voices.firstIndex(where: { $0.label == label }),
            let root = edits.voices[index].sameAs
        else { return self }
        edits.voices[index].sameAs = nil
        edits.dropIfUnused(edits.voices[index].id)
        edits.dropIfUnused(root)
        return edits
    }

    public func voiceCount(in transcript: Transcript) -> Int? {
        guard let voices = transcript.voices else { return nil }
        let labels = Set(transcript.segments.compactMap(VoiceLabel.init(of:)))
        let removed = Set(segments.filter { $0.text == "" }.map(\.index))
        let given = givenVoices
        let speaking = Set(
            transcript.segments.indices.filter { !removed.contains($0) }.compactMap { index in
                (given[index] ?? VoiceLabel(of: transcript.segments[index])).map { rootLabel(of: $0) ?? $0 }
            })
        return max(1, voices - labels.count + speaking.count)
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

    private mutating func entry(for label: VoiceLabel) -> Int {
        if let voice = voices.first(where: { $0.label == label }) { return voice.id }
        let id = (voices.map(\.id).max() ?? 0) + 1
        voices.append(Voice(id: id, track: label.track, speaker: label.speaker))
        return id
    }

    private func rootID(of id: Int) -> Int {
        voices.first { $0.id == id }?.sameAs ?? id
    }

    private func root(of label: VoiceLabel) -> Voice? {
        guard let voice = voices.first(where: { $0.label == label }) else { return nil }
        return voice.sameAs.flatMap { target in voices.first { $0.id == target } } ?? voice
    }

    private mutating func dropIfSilent(_ id: Int) {
        guard let voice = voices.first(where: { $0.id == id }), voice.isAdded,
            !voices.contains(where: { $0.sameAs == id }), !segments.contains(where: { $0.voice == id })
        else { return dropIfUnused(id) }
        voices.removeAll { $0.id == id }
    }

    private mutating func dropIfUnused(_ id: Int) {
        guard let voice = voices.first(where: { $0.id == id }), voice.name == nil, voice.sameAs == nil,
            !voices.contains(where: { $0.sameAs == id }), !segments.contains(where: { $0.voice == id })
        else { return }
        voices.removeAll { $0.id == id }
    }
}
