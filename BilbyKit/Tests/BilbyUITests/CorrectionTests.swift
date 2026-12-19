import AppKit
import BilbyCore
import Foundation
import Testing

@testable import BilbyUI

struct CorrectionTests {
    private let engine = EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m")

    private func transcript(_ segments: [Segment], timing: Timing = .segment) -> Transcript {
        Transcript(createdAt: .now, engine: engine, timing: timing, segments: segments)
    }

    private var meeting: Transcript {
        transcript([
            Segment(start: 0, end: 3, speaker: "a", text: "On attend la réponse de Mao."),
            Segment(start: 3, end: 6, speaker: "a", text: "Ensuite on signe."),
            Segment(start: 7, end: 9, speaker: "b", text: "D’accord."),
            Segment(start: 9.5, end: 12, speaker: "b", text: "Et le camion arrive à 14 h."),
        ])
    }

    private func applied(_ typed: String, to place: Int, of transcript: Transcript, edits: Edits? = nil) -> Edits {
        let current = edits ?? Edits(transcriptCreatedAt: transcript.createdAt)
        let text = TranscriptText(transcript, edits: current)
        let passage = text.layout.passages[place]
        let pieces = Correction.pieceTexts(of: passage, typed: typed)
        return Correction.segmentTexts(pieces, of: passage, lines: text.lines)
            .reduce(current) { $0.correcting($1.key, to: $1.value) }
    }

    @Test func aWordFixedInOneSentenceCorrectsOnlyItsSegment() {
        let edits = applied("On attend la réponse de Mahaut. Ensuite on signe.", to: 0, of: meeting)

        #expect(edits.segments == [Edits.SegmentEdit(index: 0, text: "On attend la réponse de Mahaut.")])
    }

    @Test func aWordAddedAtTheEndOfASentenceStaysWithIt() {
        let edits = applied("On attend la réponse de Mao, vite. Ensuite on signe.", to: 0, of: meeting)

        #expect(edits.segments == [Edits.SegmentEdit(index: 0, text: "On attend la réponse de Mao, vite.")])
    }

    @Test func theFirstWordOfTheNextSentenceStaysWithIt() {
        let edits = applied("On attend la réponse de Mao. Puis on signe.", to: 0, of: meeting)

        #expect(edits.segments == [Edits.SegmentEdit(index: 1, text: "Puis on signe.")])
    }

    @Test func textTypedAcrossTwoSegmentsGoesToTheFirstAndKeptWordsStay() {
        let edits = applied("On attend la réponse, puis on signe.", to: 0, of: meeting)

        #expect(
            edits.segments == [
                Edits.SegmentEdit(index: 0, text: "On attend la réponse, puis"),
                Edits.SegmentEdit(index: 1, text: "on signe."),
            ])
    }

    @Test func twoFixesFarApartStayInTheirOwnSegments() {
        let edits = applied("On attend la réponse de Mahaut. Ensuite on la signe.", to: 0, of: meeting)

        #expect(
            edits.segments == [
                Edits.SegmentEdit(index: 0, text: "On attend la réponse de Mahaut."),
                Edits.SegmentEdit(index: 1, text: "Ensuite on la signe."),
            ])
    }

    @Test func spacesAloneChangeNothing() {
        let edits = applied("  On attend la réponse  de Mao.\nEnsuite on signe. ", to: 0, of: meeting)

        #expect(edits.segments.isEmpty)
    }

    @Test func spacesInAOneSentencePassageChangeNothing() {
        let spaced = transcript([Segment(start: 0, end: 3, speaker: "a", text: "Bonjour  Mao,\tvraiment\u{00A0}?")])

        #expect(applied("Bonjour  Mao,\tvraiment\u{00A0}?", to: 0, of: spaced).segments.isEmpty)
        #expect(applied("Bonjour Mao, vraiment\u{00A0}?", to: 0, of: spaced).segments.isEmpty)
    }

    @Test func aNonBreakingSpaceIsKeptWhenAnotherWordChanges() {
        let french = transcript([Segment(start: 0, end: 3, speaker: "a", text: "Vraiment\u{00A0}? Oui.")])

        #expect(
            applied("Vraiment\u{00A0}? Non.", to: 0, of: french).segments == [
                Edits.SegmentEdit(index: 0, text: "Vraiment\u{00A0}? Non.")
            ])
    }

    @Test func goingBackToTheEngineTextRemovesTheCorrection() {
        let fixed = applied("On attend la réponse de Mahaut. Ensuite on signe.", to: 0, of: meeting)
        let back = applied("On attend la réponse de Mao. Ensuite on signe.", to: 0, of: meeting, edits: fixed)

        #expect(back.segments.isEmpty)
    }

    @Test func aCorrectedPassageShowsItsTextAndLosesTheTimesOfItsWords() {
        let words = transcript(
            [
                Segment(
                    start: 0, end: 2, speaker: "a", text: "Bonjour Mao.",
                    words: [Word(start: 0, end: 1, text: "Bonjour"), Word(start: 1, end: 2, text: "Mao.")]),
                Segment(
                    start: 2, end: 3, speaker: "a", text: "Ça va ?",
                    words: [Word(start: 2, end: 2.5, text: "Ça"), Word(start: 2.5, end: 3, text: "va ?")]),
            ], timing: .word)
        let edits = applied("Bonjour Mahaut. Ça va ?", to: 0, of: words)
        let passage = TranscriptText(words, edits: edits).layout.passages[0]

        #expect(passage.text == "Bonjour Mahaut. Ça va ?")
        #expect(passage.isCorrected)
        #expect(passage.pieces.map(\.state) == [.corrected, .original])
        #expect(passage.pieces[0].words.isEmpty)
        #expect(
            passage.pieces[1].words.map(\.range) == [
                NSRange(location: 16, length: 2), NSRange(location: 19, length: 2),
            ])
    }

    @Test func anEmptiedPassageIsRemovedAndItsHeadMovesToTheNextOne() {
        let split = transcript([
            Segment(start: 0, end: 3, speaker: "a", text: "Premier point."),
            Segment(start: 9, end: 12, speaker: "a", text: "Second point."),
            Segment(start: 13, end: 14, speaker: "b", text: "Oui."),
        ])
        let edits = applied("", to: 0, of: split)
        let layout = TranscriptText(split, edits: edits).layout

        #expect(edits.segments == [Edits.SegmentEdit(index: 0, text: "")])
        #expect(layout.passages.map(\.isRemoved) == [true, false, false])
        #expect(layout.passages.map(\.hasHead) == [false, true, true])
        #expect(layout.places.map(\.isRemoved) == [true, false, false])
        #expect(layout.correctedCount == 1)
        #expect(layout.text.string.hasPrefix("\(localized("Passage removed")) · \(localized("Put Back"))\n"))
        #expect(!Passage.plainText(of: layout.passages).contains("Premier"))
        #expect(layout.turns.count == 2)
    }

    @Test func emptyingOneOfTwoParagraphsOfASegmentRemovesOnlyThatOne() {
        let broken = transcript([
            Segment(start: 0, end: 6, speaker: "a", text: "Premier paragraphe.\nSecond paragraphe."),
            Segment(start: 7, end: 8, speaker: "b", text: "Oui."),
        ])
        let edits = applied("", to: 0, of: broken)
        let layout = TranscriptText(broken, edits: edits).layout

        #expect(edits.segments == [Edits.SegmentEdit(index: 0, text: "\nSecond paragraphe.")])
        #expect(layout.passages.map(\.isRemoved) == [true, false, false])
        #expect(layout.passages.map(\.isCorrected) == [false, false, false])
        #expect(layout.passages[1].hasHead)
        #expect(!layout.text.string.contains(TranscriptLayout.correctedWord))
    }

    @Test func correctingTheSecondParagraphOfASegmentKeepsTheFirst() {
        let broken = transcript([
            Segment(start: 0, end: 6, speaker: "a", text: "Premier paragraphe.\nSecond paragraphe.")
        ])
        let edits = applied("Second paragraphe corrigé.", to: 1, of: broken)
        let layout = TranscriptText(broken, edits: edits).layout

        #expect(
            edits.segments == [Edits.SegmentEdit(index: 0, text: "Premier paragraphe.\nSecond paragraphe corrigé.")])
        #expect(layout.passages.map(\.isCorrected) == [false, true])
        #expect(layout.passages.map(\.text) == ["Premier paragraphe.", "Second paragraphe corrigé."])
    }

    @Test func emptyingBothParagraphsOfASegmentWritesAnEmptyText() {
        let broken = transcript([
            Segment(start: 0, end: 6, speaker: "a", text: "Premier.\nSecond.")
        ])
        let first = applied("", to: 0, of: broken)
        let both = applied("", to: 1, of: broken, edits: first)

        #expect(both.segments == [Edits.SegmentEdit(index: 0, text: "")])
    }

    @Test func aTextWithTheWrongNumberOfLinesGoesToTheFirstParagraph() {
        let broken = transcript([
            Segment(start: 0, end: 6, speaker: "a", text: "Premier.\nSecond.")
        ])
        let edits = Edits(transcriptCreatedAt: broken.createdAt).correcting(0, to: "Un seul texte.")
        let layout = TranscriptText(broken, edits: edits).layout

        #expect(layout.passages.map(\.text) == ["Un seul texte.", ""])
        #expect(layout.passages.map(\.isRemoved) == [false, true])
        let three = Edits(transcriptCreatedAt: broken.createdAt).correcting(0, to: "Un.\nDeux.\nTrois.")
        #expect(TranscriptText(broken, edits: three).layout.passages.map(\.text) == ["Un. Deux. Trois.", ""])
    }

    @Test func puttingBackARemovedPassageGivesTheEngineTextAgain() {
        let removed = applied("", to: 0, of: meeting)
        let text = TranscriptText(meeting, edits: removed)
        let restored = Correction.restored(text.layout.passages[0], lines: text.lines, engine: meeting.segments)
            .reduce(removed) { $0.correcting($1.key, to: $1.value) }

        #expect(restored.segments.isEmpty)
    }

    @Test func voicesKeepTheNumbersOfTheEngineText() {
        let edits = Edits(transcriptCreatedAt: meeting.createdAt).correcting(0, to: "").correcting(1, to: "")
        let layout = TranscriptText(meeting, edits: edits).layout

        #expect(layout.passages.map(\.voice) == [.number(1), .number(2)])
    }

    @Test func aTranscriptWithoutTimesIgnoresCorrections() {
        let plain = transcript([Segment(text: "Bonjour.")], timing: .none)
        let edits = Edits(transcriptCreatedAt: plain.createdAt).correcting(0, to: "Salut.")

        #expect(TranscriptText(plain, edits: edits).layout.passages.map(\.text) == ["Bonjour."])
    }

    @Test func aPatchedLayoutGivesTheSameTextAsANewOne() throws {
        let before = TranscriptText(meeting, edits: Edits(transcriptCreatedAt: meeting.createdAt))
        let edits = applied("D’accord, Mahaut.", to: 1, of: meeting)
        let after = before.corrected(edits)
        let storage = NSMutableAttributedString(attributedString: before.layout.text)
        let changes = try #require(after.layout.changes(from: before.layout))
        for patch in changes.reversed() {
            storage.replaceCharacters(in: patch.range, with: patch.text)
        }

        #expect(changes.count == 1)
        #expect(storage.isEqual(to: after.layout.text))
        #expect(after.layout.text.string.contains(TranscriptLayout.correctedWord))
    }

    @Test func aParagraphWithoutAHeadIsMarkedAtItsEnd() {
        let split = transcript([
            Segment(start: 0, end: 3, speaker: "a", text: "Premier point."),
            Segment(start: 9, end: 12, speaker: "a", text: "Second point."),
        ])
        let edits = Edits(transcriptCreatedAt: split.createdAt).correcting(1, to: "Second point corrigé.")
        let layout = TranscriptText(split, edits: edits).layout
        let shown = layout.text.string as NSString
        let place = layout.places[1]

        #expect(!layout.passages[1].hasHead)
        #expect(shown.substring(with: place.body) == "Second point corrigé.")
        #expect(
            shown.substring(
                with: NSRange(location: place.body.upperBound, length: place.range.upperBound - place.body.upperBound)
            )
            .contains(TranscriptLayout.correctedWord))
    }

    @Test func aTextWithOtherSilencesIsNotPatchedButReplaced() {
        let before = TranscriptLayout(Passage.passages(of: meeting))
        let after = TranscriptLayout(
            Passage.passages(of: meeting), missing: [SoundGap(source: .voice, span: 6...7)])

        #expect(after.changes(from: before) == nil)
        #expect(before.changes(from: before)?.isEmpty == true)
    }

    @Test func theCorrectedMarkIsNotCopied() {
        let edits = applied("D’accord, Mahaut. Et le camion arrive à 14 h.", to: 1, of: meeting)
        let layout = TranscriptText(meeting, edits: edits).layout

        #expect(!Passage.plainText(of: layout.passages).contains(TranscriptLayout.correctedWord))
        #expect(Passage.plainText(of: layout.passages).contains("D’accord, Mahaut."))
    }

    @Test func editsCountAsLostWorkOnlyWithATextOrAVoice() {
        let blank = Edits(transcriptCreatedAt: .now)

        #expect(!blank.losesWorkWhenTranscribedAgain)
        #expect(blank.correcting(2, to: "Oui.").losesWorkWhenTranscribedAgain)
        #expect(blank.correcting(2, to: "Oui.").correcting(2, to: nil).segments.isEmpty)
    }
}
