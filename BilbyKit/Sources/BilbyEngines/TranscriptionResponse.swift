import BilbyCore
import Foundation

public struct TranscriptionResponse: Decodable, Hashable, Sendable {
    public var text: String?
    public var language: String?
    public var segments: [ResponseSegment]
    public var words: [ResponseWord]
    let isTranscript: Bool

    private enum CodingKeys: String, CodingKey {
        case text
        case language
        case segments
        case words
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try? container.decodeIfPresent(String.self, forKey: .text)
        language = try? container.decodeIfPresent(String.self, forKey: .language)
        let passages = try? container.decodeIfPresent([ResponseSegment].self, forKey: .segments)
        segments = passages ?? []
        isTranscript = text != nil || passages != nil
        words = (try? container.decodeIfPresent([ResponseWord].self, forKey: .words)) ?? []
    }

    public var timing: Timing {
        if !words.isEmpty || segments.contains(where: { !($0.words ?? []).isEmpty }) { return .word }
        if !segments.isEmpty { return .segment }
        return .none
    }

    var isBlank: Bool {
        text?.allSatisfy(\.isWhitespace) ?? true && !hasTimedPassages
    }

    var hasTimedPassages: Bool {
        segments.contains { !$0.text.allSatisfy(\.isWhitespace) }
    }

    public var transcriptSegments: [Segment] {
        guard hasTimedPassages else {
            let text = (text ?? "").trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { return text.isEmpty ? [] : [Segment(text: text)] }
            return TimedText(text).split(at: words.map(\.word), apart: CallTranscript.longSilence)
        }
        var next = words.startIndex
        return segments.enumerated().map { index, segment in
            var inside = segment.words ?? []
            if segment.words == nil {
                let boundary = index + 1 < segments.count ? segments[index + 1].start : .infinity
                while next < words.endIndex, words[next].start < boundary {
                    inside.append(words[next])
                    next += 1
                }
            }
            return Segment(
                start: segment.start,
                end: segment.end,
                speaker: segment.speaker,
                text: segment.text.trimmingCharacters(in: .whitespaces),
                words: inside.isEmpty ? nil : inside.map(\.word)
            )
        }
    }
}

public struct ResponseSegment: Decodable, Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    public var speaker: String?
    public var words: [ResponseWord]?

    private enum CodingKeys: String, CodingKey {
        case start
        case end
        case text
        case speaker
        case speakerID = "speaker_id"
        case words
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(TimeInterval.self, forKey: .start)
        end = try container.decode(TimeInterval.self, forKey: .end)
        text = (try? container.decodeIfPresent(String.self, forKey: .text)) ?? ""
        speaker =
            (try? container.decodeIfPresent(String.self, forKey: .speaker))
            ?? (try? container.decodeIfPresent(String.self, forKey: .speakerID))
        words = try? container.decodeIfPresent([ResponseWord].self, forKey: .words)
    }
}

public struct ResponseWord: Decodable, Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    var word: Word { Word(start: start, end: end, text: text) }

    private enum CodingKeys: String, CodingKey {
        case start
        case end
        case word
        case text
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(TimeInterval.self, forKey: .start)
        end = try container.decode(TimeInterval.self, forKey: .end)
        text =
            (try? container.decodeIfPresent(String.self, forKey: .word))
            ?? (try? container.decodeIfPresent(String.self, forKey: .text)) ?? ""
    }
}
