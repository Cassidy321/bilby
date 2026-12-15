import BilbyCore
import Foundation
import Testing

@testable import BilbyEngines

struct CallTranscriptTests {
    private let microphone = TimeMap(joining: [100..<500, 30_000..<30_300], framesPerSecond: 100)
    private let call = TimeMap(joining: [600..<1_000, 20_000..<20_500], framesPerSecond: 100)

    private func answer(
        _ track: Recording.Track, _ map: TimeMap, _ bodies: (range: ClosedRange<TimeInterval>, json: String)...
    ) throws -> TrackAnswer {
        TrackAnswer(
            track: track, map: map,
            parts: try bodies.map { part in
                let body = Data(part.json.utf8)
                let response = try JSONDecoder().decode(TranscriptionResponse.self, from: body)
                return TrackAnswer.Part(range: part.range, response: response, body: body)
            }, plan: UploadPlan(sizes: bodies.map { _ in 1 }), elapsed: 1)
    }

    private func expectTimes(
        _ segment: Segment?, _ start: Double, _ end: Double, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let segment = try #require(segment, sourceLocation: sourceLocation)
        #expect(abs((segment.start ?? -1) - start) < 0.001, sourceLocation: sourceLocation)
        #expect(abs((segment.end ?? -1) - end) < 0.001, sourceLocation: sourceLocation)
    }

    @Test func passagesAreMergedByTheTimeOfTheCall() throws {
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"","segments":[{"start":0.5,"end":3.5,"text":" Salut."},{"start":4.5,"end":6,"text":"À vendredi."}]}"#
                )),
            try answer(
                .system, call,
                (
                    0...9,
                    #"{"text":"","language":"fr","segments":[{"start":0.5,"end":2,"text":"Bonjour.","speaker_id":"speaker_1"},{"start":4.6,"end":8,"text":"On y va ?","speaker_id":"speaker_2"}]}"#
                )),
        ])

        #expect(merged.segments.map(\.text) == ["Salut.", "Bonjour.", "On y va ?", "À vendredi."])
        #expect(merged.segments.map(\.track) == [.microphone, .system, .system, .microphone])
        #expect(merged.segments.map(\.speaker) == [nil, "speaker_1", "speaker_2", nil])
        try expectTimes(merged.segments.first, 1.5, 4.5)
        try expectTimes(merged.segments.last, 300.5, 302)
        #expect(merged.timing == .segment)
        #expect(merged.language == "fr")
    }

    @Test func atTheSameTimeTheMicrophoneComesFirst() throws {
        let body =
            #"{"text":"Oui.","segments":[{"start":0.5,"end":1,"text":"Oui."},{"start":0.5,"end":1,"text":"Non."}]}"#
        let merged = CallTranscript.merge([
            try answer(.system, call, (0...9, body)), try answer(.microphone, call, (0...9, body)),
        ])

        #expect(merged.segments.map(\.track) == [.microphone, .microphone, .system, .system])
        #expect(merged.segments.map(\.text) == ["Oui.", "Non.", "Oui.", "Non."])
    }

    @Test func aPassageAcrossALongSilenceIsSplitWhenWordsAreTimed() throws {
        let words =
            #"[{"word":"Salut","start":0.5,"end":1},{"word":" tous","start":1,"end":3.4},{"word":"à","start":4.5,"end":4.7},{"word":"vendredi","start":4.7,"end":6}]"#
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Salut à tous, à vendredi.","speaker":"a","words":\#(words)}]}"#
                ))
        ])

        #expect(merged.segments.map(\.text) == ["Salut à tous,", "à vendredi."])
        #expect(merged.segments.map { $0.words?.count } == [2, 2])
        #expect(merged.segments.allSatisfy { $0.track == .microphone && $0.speaker == "a" })
        try expectTimes(merged.segments.first, 1.5, 4.4)
        try expectTimes(merged.segments.last, 300.5, 302)
        #expect(merged.timing == .word)
    }

    @Test func aWordStretchedOverTheSilenceStopsAtTheCut() throws {
        let words =
            #"[{"word":"Salut","start":0.5,"end":3},{"word":"tous","start":3,"end":4.6},{"word":"à","start":4.6,"end":4.8},{"word":"vendredi","start":4.8,"end":6}]"#
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Salut tous, à vendredi.","words":\#(words)}]}"#
                ))
        ])

        #expect(merged.segments.map(\.text) == ["Salut tous,", "à vendredi."])
        try expectTimes(merged.segments.first, 1.5, 5)
        try expectTimes(merged.segments.last, 300.6, 302)
    }

    @Test func aWordThatStartsTooEarlyGoesWhereMostOfItIs() throws {
        let words =
            #"[{"word":"Salut","start":0.5,"end":3.4},{"word":"à","start":3.4,"end":4.7},{"word":"vendredi","start":4.7,"end":6}]"#
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Salut, à vendredi.","words":\#(words)}]}"#
                ))
        ])

        #expect(merged.segments.map(\.text) == ["Salut,", "à vendredi."])
        try expectTimes(merged.segments.last, 300, 302)
    }

    @Test func withoutWordsAPassageAcrossALongSilenceKeepsItsStart() throws {
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (0...7, #"{"text":"","segments":[{"start":0.5,"end":6,"text":"Salut. À vendredi."}]}"#))
        ])

        #expect(merged.segments.map(\.text) == ["Salut. À vendredi."])
        try expectTimes(merged.segments.first, 1.5, 302)
    }

    @Test func aSentenceThatStartsWhereTheLastOneEndedStaysWithItsOwnWords() throws {
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"","segments":[{"start":0,"end":3.6,"text":"Salut."},{"start":3.6,"end":6,"text":"À vendredi."}]}"#
                ))
        ])

        try expectTimes(merged.segments.first, 1, 4.6)
        try expectTimes(merged.segments.last, 300, 302)
    }

    @Test func aWordOfTheNextSentenceDoesNotStretchThisOne() throws {
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"","segments":[{"start":0.5,"end":3.5,"text":"Salut."},{"start":4.52,"end":6,"text":"À vendredi."}],"words":[{"word":"Salut","start":0.5,"end":3.4},{"word":"À","start":4.5,"end":4.7},{"word":"vendredi","start":4.7,"end":6}]}"#
                ))
        ])

        #expect(merged.segments.map(\.text) == ["Salut.", "À vendredi."])
        try expectTimes(merged.segments.first, 1.5, 4.4)
        #expect(merged.segments.first?.words?.map(\.text) == ["Salut"])
    }

    @Test func wordsWithoutPassagesAreStillPlacedInTheCall() throws {
        let merged = CallTranscript.merge([
            try answer(
                .microphone, microphone,
                (
                    0...7,
                    #"{"text":"Salut. À vendredi.","words":[{"word":"Salut","start":0.5,"end":3.4},{"word":"À","start":4.5,"end":4.7},{"word":"vendredi","start":4.7,"end":6}]}"#
                ))
        ])

        #expect(merged.segments.map(\.text) == ["Salut.", "À vendredi."])
        try expectTimes(merged.segments.last, 300.5, 302)
    }

    @Test func aChunkIsPlacedInTheUploadBeforeGoingBackToTheCall() throws {
        let merged = CallTranscript.merge([
            try answer(
                .system, call,
                (0...3, #"{"text":"","segments":[{"start":1,"end":30,"text":"Un.","speaker":"a"}]}"#),
                (3...9, #"{"text":"","segments":[{"start":2,"end":3,"text":"Deux.","speaker":"a"}]}"#))
        ])

        #expect(merged.segments.map(\.speaker) == ["1:a", "2:a"])
        try expectTimes(merged.segments.first, 7, 9)
        try expectTimes(merged.segments.last, 201, 202)
    }

    @Test func anEmptyTrackSaysNothingAndDoesNotLowerTheTiming() throws {
        let merged = CallTranscript.merge([
            try answer(.microphone, microphone, (0...7, #"{"text":" ","segments":[{"start":0,"end":1,"text":" "}]}"#)),
            try answer(
                .system, call,
                (
                    0...9,
                    #"{"text":"Oui","segments":[{"start":0.5,"end":1,"text":"Oui"}],"words":[{"word":"Oui","start":0.5,"end":1}]}"#
                )),
        ])

        #expect(merged.segments.map(\.text) == ["Oui"])
        #expect(merged.timing == .word)
    }
}
