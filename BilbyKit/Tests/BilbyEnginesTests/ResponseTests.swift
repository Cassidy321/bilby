import BilbyCore
import BilbyStorage
import Foundation
import Testing

@testable import BilbyEngines

struct ResponseTests {
    private func decode(_ name: String) throws -> TranscriptionResponse {
        try JSONDecoder().decode(TranscriptionResponse.self, from: Fixture.data(name))
    }

    @Test func mistralWithoutTimesGivesPlainText() throws {
        let response = try decode("mistral-plain")
        #expect(response.timing == .none)
        let segments = response.transcriptSegments
        #expect(segments.count == 1)
        #expect(segments[0].start == nil)
        #expect(segments[0].text.hasPrefix("Bon, on commence."))
    }

    @Test func mistralSegmentsAreTimedAndTrimmed() throws {
        let response = try decode("mistral-segments")
        #expect(response.timing == .segment)
        let segments = response.transcriptSegments
        #expect(segments.count == 15)
        #expect(segments[1].text == "Le premier point, c'est la date de sortie de la version bêta.")
        #expect(segments[1].start == 1.5)
        #expect(segments.allSatisfy { $0.speaker == nil })
    }

    @Test func mistralDiarizationReadsSpeakerID() throws {
        let speakers = try decode("mistral-diarize").transcriptSegments.compactMap(\.speaker)
        #expect(speakers.count == 15)
        #expect(Set(speakers) == ["speaker_1", "speaker_2"])
        #expect(speakers.prefix(4) == ["speaker_1", "speaker_1", "speaker_2", "speaker_2"])
    }

    @Test func verboseJSONWordsGoInsideTheirSegment() throws {
        let response = try decode("groq-verbose")
        #expect(response.timing == .word)
        let segments = response.transcriptSegments
        #expect(segments.map(\.text) == ["Bonjour à tous.", "On commence."])
        #expect(segments[0].words?.map(\.text) == ["Bonjour", "à", "tous."])
        #expect(segments[1].words?.first?.start == 2.0)
    }

    @Test func aWordThatOverrunsItsSegmentIsKept() throws {
        let json = #"""
            {"text":"Bonjour à tous. On commence.",
             "segments":[{"start":0.0,"end":1.8,"text":"Bonjour à tous."},{"start":2.0,"end":4.2,"text":"On commence."}],
             "words":[{"word":"Bonjour","start":0.0,"end":0.6},{"word":"à","start":0.6,"end":0.8},
                      {"word":"tous.","start":0.8,"end":1.83},{"word":"On","start":2.0,"end":2.3},
                      {"word":"commence.","start":2.3,"end":4.25}]}
            """#
        let segments = try JSONDecoder().decode(TranscriptionResponse.self, from: Data(json.utf8)).transcriptSegments

        #expect(segments[0].words?.map(\.text) == ["Bonjour", "à", "tous."])
        #expect(segments[1].words?.map(\.text) == ["On", "commence."])
    }

    private let wordsWithoutPassages = #"""
        {"text":" Bonjour à tous. On commence.",
         "words":[{"word":"Bonjour","start":1.0,"end":1.6},{"word":"à","start":1.6,"end":1.8},
                  {"word":"tous.","start":1.8,"end":2.3},{"word":"On","start":6.0,"end":6.3},
                  {"word":"commence.","start":6.3,"end":7.0}]}
        """#

    @Test func wordsWithoutPassagesKeepTheirTimes() throws {
        let response = try JSONDecoder().decode(TranscriptionResponse.self, from: Data(wordsWithoutPassages.utf8))

        #expect(response.timing == .word)
        #expect(response.transcriptSegments.map(\.text) == ["Bonjour à tous.", "On commence."])
        #expect(response.transcriptSegments.map(\.start) == [1, 6])
        #expect(response.transcriptSegments.map(\.end) == [2.3, 7])
        #expect(
            response.transcriptSegments.map { $0.words?.map(\.text) } == [
                ["Bonjour", "à", "tous."], ["On", "commence."],
            ])
    }

    @Test func wordsWithoutPassagesAreShiftedWithTheirChunk() throws {
        let response = try JSONDecoder().decode(TranscriptionResponse.self, from: Data(wordsWithoutPassages.utf8))
        let merged = ChunkPlanner.merge([(0, response), (600, response)])

        #expect(merged.timing == .word)
        #expect(merged.segments.map(\.start) == [1, 6, 601, 606])
        #expect(merged.segments.last?.words?.first?.start == 606)
    }

    @Test func unknownFieldsNeverFail() throws {
        let json = #"{"text":"Salut","segments":[{"start":0,"end":1,"text":"Salut","confidence":0.9}],"new":{"a":1}}"#
        let response = try JSONDecoder().decode(TranscriptionResponse.self, from: Data(json.utf8))
        #expect(response.transcriptSegments.first?.text == "Salut")
    }

    @Test func oneResponseIsKeptAsIs() throws {
        let merged = ChunkPlanner.merge([(0, try decode("mistral-diarize"))])
        #expect(merged.segments.first?.speaker == "speaker_1")
        #expect(merged.timing == .segment)
    }

    @Test func chunksShiftTimesPrefixSpeakersAndKeepTheWeakestTiming() throws {
        let merged = ChunkPlanner.merge([(0, try decode("groq-verbose")), (600, try decode("mistral-diarize"))])

        let second = try #require(merged.segments.first { $0.speaker?.hasPrefix("2:") == true })
        #expect(second.start == 600)
        #expect(second.speaker == "2:speaker_1")
        #expect(merged.segments.first?.words?.first?.start == 0)
        #expect(merged.timing == .segment)
    }
}
