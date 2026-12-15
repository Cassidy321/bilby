import BilbyCore
import Foundation
import Testing

@testable import BilbyEngines

struct SilenceSplitTests {
    private let map = TimeMap(joining: [100..<500, 30_000..<30_300], framesPerSecond: 100)

    private func merge(_ json: String, _ map: TimeMap? = nil) throws -> [Segment] {
        let map = map ?? self.map
        let body = Data(json.utf8)
        let response = try JSONDecoder().decode(TranscriptionResponse.self, from: body)
        let merged = CallTranscript.merge([
            TrackAnswer(
                track: .microphone, map: map,
                parts: [TrackAnswer.Part(range: 0...map.uploadDuration, response: response, body: body)],
                plan: UploadPlan(sizes: [1]), elapsed: 1)
        ])
        return merged.segments
    }

    @Test func openingPunctuationStaysWithTheSentenceItOpens() throws {
        let segments = try merge(
            #"{"text":"Hola. ¿Qué tal?","segments":[{"start":0.5,"end":6,"text":"Hola. ¿Qué tal?"}],"words":[{"word":"Hola","start":0.5,"end":3.4},{"word":"Qué","start":4.5,"end":4.7},{"word":"tal","start":4.7,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Hola.", "¿Qué tal?"])
    }

    @Test func aWordTheEngineDidNotTimeStaysWithItsSentence() throws {
        let segments = try merge(
            #"{"text":"Salut. Non, je ne crois pas.","segments":[{"start":0.5,"end":6,"text":"Salut. Non, je ne crois pas."}],"words":[{"word":"Salut","start":0.5,"end":3.4},{"word":"je","start":4.8,"end":5},{"word":"ne","start":5,"end":5.2},{"word":"crois","start":5.2,"end":5.6},{"word":"pas","start":5.6,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Salut.", "Non, je ne crois pas."])
    }

    @Test func aWordWrittenDifferentlyDoesNotSendItsSentenceBack() throws {
        let segments = try merge(
            #"{"text":"Salut. 20 % de marge.","segments":[{"start":0.5,"end":6,"text":"Salut. 20 % de marge."}],"words":[{"word":"Salut","start":0.5,"end":3.4},{"word":"20%","start":4.5,"end":5},{"word":"de","start":5,"end":5.2},{"word":"marge","start":5.2,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Salut.", "20 % de marge."])
    }

    @Test func aStrayWordDoesNotPullTheNextSentenceBeforeTheSilence() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0,"end":1.5,"text":"On y va, oui."},{"start":1.5,"end":6,"text":"Alors bonjour. Et oui, à vendredi."}],"words":[{"word":"On","start":0,"end":0.5},{"word":"y","start":0.5,"end":0.7},{"word":"va","start":0.7,"end":1},{"word":"oui","start":1.5,"end":1.7},{"word":"Alors","start":1.8,"end":2.2},{"word":"bonjour","start":2.2,"end":3.4},{"word":"Et","start":4.5,"end":4.7},{"word":"oui","start":4.7,"end":5},{"word":"à","start":5,"end":5.2},{"word":"vendredi","start":5.2,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["On y va, oui.", "Alors bonjour.", "Et oui, à vendredi."])
    }

    @Test func aShortWordIsNotFoundInsideALaterOne() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Euh bien. Alors il a raison."}],"words":[{"word":"Heu","start":0.5,"end":1},{"word":"a","start":1,"end":1.2},{"word":"bien","start":1.2,"end":3.4},{"word":"Alors","start":4.5,"end":4.7},{"word":"il","start":4.7,"end":5},{"word":"a","start":5,"end":5.2},{"word":"raison","start":5.2,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Euh bien.", "Alors il a raison."])
    }

    @Test func aContiguousPassageThatStartsJustBeforeTheSilenceGoesAfterIt() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0,"end":3.4,"text":"Salut."},{"start":3.4,"end":6,"text":"À vendredi."}]}"#
        )
        #expect((segments.last?.start ?? 0) >= 300)
    }

    @Test func passagesWithoutTheirTextFallBackOnTheWords() throws {
        let segments = try merge(
            #"{"text":"Salut. À vendredi.","segments":[{"start":0,"end":6}],"words":[{"word":"Salut","start":0.5,"end":3.4},{"word":"À","start":4.5,"end":4.7},{"word":"vendredi","start":4.7,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Salut.", "À vendredi."])
    }

    @Test func frenchPunctuationAfterASpaceStaysWithItsSentence() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Ça va ? « Oui », dit-il."}],"words":[{"word":"Ça","start":0.5,"end":1},{"word":"va","start":1,"end":3.4},{"word":"Oui","start":4.5,"end":4.7},{"word":"dit-il","start":4.7,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Ça va ?", "« Oui », dit-il."])
    }

    @Test func aWordWrittenDifferentlyBeforeTheSilenceStaysThere() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0.5,"end":6,"text":"On dit 20. À demain."}],"words":[{"word":"On","start":0.5,"end":1},{"word":"dit","start":1,"end":2},{"word":"vingt","start":2,"end":3.4},{"word":"À","start":4.5,"end":4.7},{"word":"demain","start":4.7,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["On dit 20.", "À demain."])
    }

    @Test func unknownWordsBeforeALateMatchNeverMoveACutBack() throws {
        let map = TimeMap(
            joining: [0..<300, 10_000..<10_300, 20_000..<20_300], framesPerSecond: 100)
        let segments = try merge(
            #"{"text":"Un deux trois quatre.","words":[{"word":"one","start":0.5,"end":1},{"word":"two","start":1,"end":2.4},{"word":"three","start":3.5,"end":5.4},{"word":"deux","start":6.5,"end":7},{"word":"trois","start":7,"end":8.4}]}"#,
            map)
        #expect(segments.map(\.text).joined(separator: " ") == "Un deux trois quatre.")
        #expect(segments.last?.start == 200.5)
    }

    @Test func wordsOutOfOrderNeverEndASentenceBeforeItStarts() throws {
        let segments = try merge(
            #"{"text":"Un deux.","words":[{"word":"Un","start":2,"end":2.5},{"word":"deux","start":0.5,"end":1}]}"#)
        #expect(segments.map(\.text) == ["Un deux."])
        #expect(segments.allSatisfy { ($0.end ?? 0) >= ($0.start ?? .infinity) })
    }

    @Test func aLanguageWithoutSpacesIsSplitToo() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0.5,"end":6,"text":"こんにちは。また明日。"}],"words":[{"word":"こんにちは","start":0.5,"end":3.4},{"word":"また","start":4.5,"end":5},{"word":"明日","start":5,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["こんにちは。", "また明日。"])
    }

    @Test func aPassageThatEndsJustAfterTheSilenceStaysBeforeIt() throws {
        let segments = try merge(#"{"text":"","segments":[{"start":0.5,"end":4.6,"text":"Salut."}]}"#)
        #expect((segments.last?.end ?? 0) == 5)
    }

    @Test(arguments: [3.6, 3.45, 3.4, 4.6])
    func aWordThatStartsWhereTheLastOneEndedIsStillSplitAtTheSilence(boundary: Double) throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Salut. À vendredi."}],"words":[{"word":"Salut","start":0.5,"end":\#(boundary)},{"word":"À","start":\#(boundary),"end":4.8},{"word":"vendredi","start":4.8,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Salut.", "À vendredi."])
    }

    @Test func aShortFirstWordThatStartsTooEarlyStaysWithItsSentence() throws {
        let segments = try merge(
            #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Salut. À vendredi."}],"words":[{"word":"Salut","start":0.5,"end":3.3},{"word":"À","start":3.3,"end":4.6},{"word":"vendredi","start":4.6,"end":6}]}"#
        )
        #expect(segments.map(\.text) == ["Salut.", "À vendredi."])
    }

    @Test func oneWordWrittenDifferentlyDoesNotCollapseTheRestOfTheCall() throws {
        let map = TimeMap(
            joining: [0..<300, 10_000..<10_300, 20_000..<20_300, 30_000..<30_300], framesPerSecond: 100)
        let segments = try merge(
            #"{"text":"Heu, bonjour. On commence. Le budget, euh, demain.","words":[{"word":"euh","start":0.5,"end":1},{"word":"bonjour","start":1,"end":2.4},{"word":"On","start":3.5,"end":4},{"word":"commence","start":4,"end":5.4},{"word":"Le","start":6.5,"end":7},{"word":"budget","start":7,"end":8.4},{"word":"euh","start":9.5,"end":10},{"word":"demain","start":10,"end":11.4}]}"#,
            map)
        #expect(segments.map(\.text) == ["Heu, bonjour.", "On commence.", "Le budget,", "euh, demain."])
    }
}
