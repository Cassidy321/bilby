import AppKit
import BilbyCore
import Foundation
import SwiftUI
import Testing

@testable import BilbyUI

struct ReaderTests {
    private let engine = EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m")

    private func transcript(_ timing: Timing, _ segments: [Segment]) -> Transcript {
        Transcript(createdAt: .now, engine: engine, timing: timing, segments: segments)
    }

    private func voice(_ number: Int) -> String { localized("Voice \(number)") }

    @Test func voicesAreNumberedInTheOrderTheySpeakAndNotRepeatedWhenTheyGoOn() {
        let passages = Passage.passages(
            of: transcript(
                .segment,
                [
                    Segment(start: 0, end: 4, speaker: "speaker_2", text: " On commence par le"),
                    Segment(start: 4, end: 7, speaker: "speaker_2", text: "budget."),
                    Segment(start: 9.5, end: 11, speaker: "speaker_2", text: "Ensuite, l’export."),
                    Segment(start: 11, end: 12, speaker: "speaker_0", text: "D’accord."),
                    Segment(start: 12, end: 13, speaker: "speaker_2", text: "Bien."),
                ]))

        #expect(passages.map(\.text) == ["On commence par le budget.", "Ensuite, l’export.", "D’accord.", "Bien."])
        #expect(passages.map(\.voice) == [.number(1), .number(1), .number(2), .number(1)])
        #expect(passages.map(\.continues) == [false, true, false, false])
        #expect(passages.map(\.hasHead) == [true, false, true, true])
        #expect(passages.map { $0.voiceName(VoiceNames()) } == [voice(1), voice(1), voice(2), voice(1)])
    }

    @Test func theMicrophoneIsMeWhateverTheEngineCallsIt() {
        let passages = Passage.passages(
            of: transcript(
                .segment,
                [
                    Segment(start: 0, end: 2, track: .microphone, speaker: "speaker_2", text: "Salut."),
                    Segment(start: 2.5, end: 4, track: .microphone, speaker: "speaker_1", text: "Tu m’entends ?"),
                    Segment(start: 5, end: 6, track: .system, speaker: "speaker_1", text: "Très bien."),
                    Segment(start: 6, end: 7, track: .system, speaker: "speaker_2", text: "Moi aussi."),
                    Segment(start: 7, end: 8, track: .microphone, text: "Parfait."),
                ]))

        #expect(passages.map(\.text) == ["Salut. Tu m’entends ?", "Très bien.", "Moi aussi.", "Parfait."])
        #expect(passages.map(\.voice) == [.me, .number(1), .number(2), .me])
        #expect(passages.map { $0.voiceName(VoiceNames()) } == [localized("Me"), voice(1), voice(2), localized("Me")])
        #expect(Passage.plainText(of: passages).hasPrefix("\(localized("Me")) · 0:00\nSalut."))
    }

    @Test func aCallWhoseVoicesAreNotSeparatedIsNamedAsAWhole() {
        let passages = Passage.passages(
            of: transcript(
                .segment,
                [
                    Segment(start: 0, end: 2, track: .system, text: "Bonjour."),
                    Segment(start: 2, end: 3, track: .microphone, text: "Salut."),
                    Segment(start: 3, end: 4, track: .system, text: "On commence ?"),
                ]))

        #expect(passages.map(\.voice) == [.call, .me, .call])
        #expect(
            passages.map { $0.voiceName(VoiceNames()) } == [
                localized("The call"), localized("Me"), localized("The call"),
            ])
        #expect(passages.map(\.hasHead) == [true, true, true])
    }

    @Test func aLongMonologueBreaksAtASentenceEndNotInTheMiddleOfOne() {
        let sentence = String(repeating: "On reprend le point sur le budget et les retours de la bêta, ", count: 9)
        let passages = Passage.passages(
            of: transcript(
                .segment,
                [
                    Segment(start: 0, end: 30, speaker: "a", text: sentence + "fin."),
                    Segment(start: 30, end: 40, speaker: "a", text: "Puis l’export,"),
                    Segment(start: 40, end: 50, speaker: "a", text: "qui attend."),
                ]))

        #expect(passages.count == 2)
        #expect(passages[1].text == "Puis l’export, qui attend.")
        #expect(passages[1].continues)
    }

    @Test func withoutVoicesEachParagraphKeepsItsTime() {
        let passages = Passage.passages(
            of: transcript(
                .word,
                [
                    Segment(start: 0, end: 3, text: "Bonjour,"),
                    Segment(start: 3, end: 4, text: "on y va."),
                    Segment(
                        start: 7, end: 9, text: "Premier point.", words: [Word(start: 7, end: 7.5, text: "Premier")]),
                ]))

        #expect(passages.map(\.text) == ["Bonjour, on y va.", "Premier point."])
        #expect(passages.map(\.voice) == [nil, nil])
        #expect(passages.map(\.time) == ["0:00", "0:07"])
        #expect(passages.allSatisfy { $0.hasHead && !$0.continues })
    }

    @Test func withoutTimingTheTextIsPlainParagraphs() {
        let passages = Passage.passages(
            of: transcript(
                .none, [Segment(start: 0, text: "Premier paragraphe.\n\nSecond paragraphe.\n"), Segment(text: "  ")]))

        #expect(passages.map(\.text) == ["Premier paragraphe.", "Second paragraphe."])
        #expect(passages.allSatisfy { $0.time == nil && $0.voice == nil && !$0.hasHead })
        #expect(passages.map(\.continues) == [false, true])
    }

    @Test(arguments: [(9.7, "0:09"), (65, "1:05"), (3599, "59:59"), (3725.2, "1:02:05"), (36000, "10:00:00")])
    func timesShowTheHourOnlyPastOne(seconds: Double, expected: String) {
        #expect(Passage(start: seconds, text: "").time == expected)
    }

    @Test func theCopiedTextReadsLikeTheScreen() {
        let passages = Passage.passages(
            of: transcript(
                .segment,
                [
                    Segment(start: 0, end: 4, speaker: "a", text: "On commence"),
                    Segment(start: 4, end: 7, speaker: "a", text: "par le budget."),
                    Segment(start: 10, end: 12, speaker: "a", text: "Puis l’export."),
                    Segment(start: 3725, end: 3730, speaker: "b", text: "D’accord."),
                ]))

        #expect(
            Passage.plainText(of: passages)
                == "\(voice(1)) · 0:00\nOn commence par le budget.\nPuis l’export.\n\n\(voice(2)) · 1:02:05\nD’accord.\n"
        )
        #expect(Passage.plainText(of: []) == "")
    }

    @Test func plainTextWithoutHeads() {
        let passages = Passage.passages(of: transcript(.none, [Segment(text: "Un."), Segment(text: "Deux.")]))

        #expect(Passage.plainText(of: passages) == "Un.\n\nDeux.\n")
    }

    @Test func theScreenTextIsOneTextWithOneTurnPerVoiceChange() {
        let passages = Passage.passages(
            of: transcript(
                .segment,
                [
                    Segment(start: 0, speaker: "a", text: "On commence."),
                    Segment(start: 4, speaker: "a", text: "Par le budget."),
                    Segment(start: 9, speaker: "b", text: "D’accord."),
                ]))

        let layout = TranscriptLayout(passages)

        #expect(
            layout.text.string
                == "\(voice(1))\u{00A0}0:00\nOn commence.\nPar le budget.\n\(voice(2))\u{00A0}0:09\nD’accord.")
        #expect(layout.turns.count == 2)
        let first = (layout.text.string as NSString).substring(with: layout.turns[0].range)
        #expect(first.hasSuffix("Par le budget.\n"))
        #expect(layout.turns[1].range.upperBound == layout.text.length)
        #expect(layout.turns[1].label(layout.names).contains(voice(2)))
        #expect(layout.turns[1].label(layout.names).contains("D’accord."))
    }

    @Test func aLongTranscriptIsOneTextWithEveryTurn() {
        let segments = (0..<1500).map { index in
            Segment(
                start: Double(index) * 6, speaker: "speaker_\(index % 3)",
                text: "Passage \(index) : on reprend le point sur le budget, les retours de la bêta et l’export.")
        }

        let layout = TranscriptLayout(Passage.passages(of: transcript(.segment, segments)))

        #expect(layout.turns.count == 1500)
        #expect(
            layout.text.string.hasSuffix(
                "Passage 1499 : on reprend le point sur le budget, les retours de la bêta et l’export."))
        #expect(layout.turns.last?.label(layout.names).contains(localized("Voice \(3)")) == true)
    }

    private let spoken = [
        Segment(start: 0, end: 4, track: .microphone, text: "On reste à trois."),
        Segment(start: 20, end: 24, track: .system, speaker: "a", text: "Allô ?"),
        Segment(start: 30, end: 34, track: .system, speaker: "a", text: "On ne t’entend plus."),
        Segment(start: 60, end: 64, track: .microphone, text: "Me revoilà."),
    ]

    private func lines(missing: [SoundGap], timing: Timing = .segment) -> [String] {
        let segments = timing == .none ? spoken.map { Segment(track: $0.track, text: $0.text) } : spoken
        return TranscriptLayout(Passage.passages(of: transcript(timing, segments)), missing: missing)
            .text.string.components(separatedBy: "\n")
    }

    @Test func missingSoundIsSaidAtItsPlaceInTheText() {
        let voice = localized("Your voice isn’t recorded here · \("0:12") – \("0:55")")
        let lines = lines(missing: [SoundGap(source: .voice, span: 12...55)])
        #expect(lines.firstIndex(of: voice) == 2)
        #expect(lines.count == 8)

        let both = localized("Your voice and the call aren’t recorded here · \("1:10") – \("1:30")")
        #expect(self.lines(missing: [SoundGap(source: .both, span: 70...90)]).last == both)

        let call = localized("The call isn’t recorded here · \("0:25") – \("0:40")")
        let around = self.lines(missing: [SoundGap(source: .call, span: 25...40)])
        #expect(around.firstIndex(of: call) == 4)
        #expect(around[5] == "\(localized("Voice \(1)"))\u{00A0}0:30")
        #expect(
            self.lines(missing: [SoundGap(source: .call, span: 25...40)], timing: .none)
                == self.lines(missing: [], timing: .none))
    }

    @Test func aPlaceInTheTextKnowsItsPassage() throws {
        let missing = [SoundGap(source: .voice, span: 12...55), SoundGap(source: .both, span: 70...90)]
        let layout = TranscriptLayout(Passage.passages(of: transcript(.segment, spoken)), missing: missing)
        let text = layout.text.string as NSString
        func place(_ words: String) -> Place? { layout.place(at: text.range(of: words).location) }

        #expect(layout.places.map(\.start) == [0, 20, 30, 60])
        #expect(layout.places.map(\.canStartHere) == [false, false, true, false])
        #expect(place("trois")?.start == 0)
        #expect(place("0:20")?.start == 20)
        #expect(place("entend")?.start == 30)
        #expect(place("0:12") == nil)
        #expect(place("1:10") == nil)
        #expect(layout.place(at: text.length) == nil)
        #expect(TranscriptLayout([]).place(at: 0) == nil)
    }

    @Test func everyTimeInTheTextLeadsToTheAudio() {
        let missing = [SoundGap(source: .voice, span: 12...55)]
        let layout = TranscriptLayout(Passage.passages(of: transcript(.segment, spoken)), missing: missing)
        var times: [String: TimeInterval] = [:]
        layout.text.enumerateAttribute(.link, in: NSRange(location: 0, length: layout.text.length)) { link, range, _ in
            guard let time = link.flatMap(TimeLink.time) else { return }
            times[(layout.text.string as NSString).substring(with: range)] = time
        }
        #expect(times == ["0:00": 0, "0:12": 12, "0:55": 55, "0:20": 20, "1:00": 60])
    }

    @Test @MainActor func aClickOnATimePlaysFromItUnlessTheAudioCannotPlay() throws {
        let text = ReaderTextView(usingTextLayoutManager: true)
        text.configure()
        var played: [TimeInterval] = []
        text.clicked(onLink: try #require(TimeLink.url(43.5)), at: 0)
        #expect(text.linkTextAttributes?[.underlineStyle] == nil)

        text.play = { played.append($0) }
        #expect(text.linkTextAttributes?[.underlineStyle] != nil)
        text.clicked(onLink: try #require(TimeLink.url(43.5)), at: 0)
        text.clicked(onLink: try #require(URL(string: "https://example.org")), at: 0)
        #expect(played == [43.5])

        text.play = nil
        #expect(text.linkTextAttributes?[.underlineStyle] == nil)
    }

    private func linePitches(of layout: TranscriptLayout, width: CGFloat) -> [CGFloat] {
        let storage = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: 0))
        container.lineFragmentPadding = 0
        manager.textContainer = container
        storage.textStorage?.setAttributedString(layout.text)
        manager.ensureLayout(for: manager.documentRange)
        var tops: [CGFloat] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) {
            fragment in
            let origin = fragment.layoutFragmentFrame.minY
            tops += fragment.textLineFragments.map { origin + $0.typographicBounds.minY }
            return true
        }
        return zip(tops.dropFirst(), tops).map { $0 - $1 }
    }

    @Test func linesOfAPassageAreSpacedForReading() {
        let sentence = String(repeating: "On reprend le point sur le budget et les retours de la bêta. ", count: 6)
        let layout = TranscriptLayout(Passage.passages(of: transcript(.none, [Segment(text: sentence)])))

        let pitches = linePitches(of: layout, width: 400)

        #expect(pitches.count > 2)
        #expect(pitches.allSatisfy { abs($0 - 14 * TranscriptLayout.lineHeight) < 1 }, "\(pitches)")
    }

    @MainActor
    private func reader(_ layout: TranscriptLayout?) -> some View {
        ReaderView(
            header: Color.clear.frame(height: 100), player: Color.clear, layout: layout, play: nil, follower: nil)
    }

    @MainActor
    private func textView(in view: NSView) -> ReaderTextView? {
        view as? ReaderTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    @Test(arguments: [600, 2400]) @MainActor func theTextFillsTheColumnBetweenTheMargins(width: CGFloat) throws {
        let segments = [Segment(start: 0, text: "On reprend le point sur le budget.")]
        let layout = TranscriptLayout(Passage.passages(of: transcript(.segment, segments)))
        let host = NSHostingView(rootView: reader(layout))
        host.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        host.layoutSubtreeIfNeeded()

        let text = try #require(textView(in: host))

        #expect(text.textContainerOrigin.x == ReaderSize.margin)
        #expect(text.textContainer?.size.width == width - ReaderSize.margin * 2)
        #expect(text.header.frame.minX == ReaderSize.margin)
        #expect(text.header.frame.width == width - ReaderSize.margin * 2)
    }

    private final class Key: NSView {
        private(set) var heard = 0
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {
            heard += 1
            nextResponder?.keyDown(with: event)
        }
    }

    @Test @MainActor func aKeyPressedOnAButtonAboveTheTextIsNotTakenByTheText() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let text = ReaderTextView(usingTextLayoutManager: true)
        text.configure()
        let page = Key()
        let button = Key()
        page.addSubview(text)
        text.header.addSubview(button)
        window.contentView = page
        #expect(window.makeFirstResponder(button))

        window.sendEvent(
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)))

        #expect(button.heard == 1)
        #expect(page.heard == 1)
    }

    @Test @MainActor func voiceOverSkipsTheTextUntilThereIsOne() throws {
        let host = NSHostingView(rootView: reader(nil))
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        #expect(!text.isAccessibilityElement())

        text.show(
            TranscriptLayout(
                Passage.passages(of: transcript(.segment, [Segment(start: 0, text: "On reprend le budget.")]))))
        #expect(text.isAccessibilityElement())
    }

    @Test func aTextSlowToWrapWaitsForAPauseInTheResize() {
        #expect(!TextWrap.waits(after: 0))
        #expect(!TextWrap.waits(after: 0.009))
        #expect(TextWrap.waits(after: 0.1))
    }

    @Test @MainActor func aTextLeftBehindByTheResizeFillsTheColumnAtItsEnd() throws {
        let layout = TranscriptLayout(
            Passage.passages(of: transcript(.segment, [Segment(start: 0, text: "On reprend le point sur le budget.")])))
        let host = NSHostingView(rootView: reader(layout))
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        text.textContainer?.size.width = 100

        text.viewDidEndLiveResize()

        #expect(text.textContainer?.size.width == 600 - ReaderSize.margin * 2)
    }

    @Test @MainActor func aTextThatArrivesIsDrawnDownToTheBottomOfTheWindow() throws {
        let segments = (0..<100).map {
            Segment(start: Double($0) * 6, speaker: "speaker_\($0 % 2)", text: "On reprend le point sur le budget.")
        }
        let host = NSHostingView(rootView: reader(nil))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        host.rootView = reader(TranscriptLayout(Passage.passages(of: transcript(.segment, segments))))
        host.layoutSubtreeIfNeeded()

        let text = try #require(textView(in: host))
        let shown = text.visibleRect
        #expect(shown.height == 600)
        let bottom = CGRect(
            x: shown.minX, y: shown.maxY - PlayerSize.room, width: shown.width, height: PlayerSize.room)
        let bitmap = try #require(text.bitmapImageRepForCachingDisplay(in: bottom))
        text.cacheDisplay(in: bottom, to: bitmap)
        let inked = (0..<bitmap.pixelsHigh).filter { y in
            (0..<bitmap.pixelsWide).contains { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        #expect(inked.count > bitmap.pixelsHigh / 4)
        #expect((inked.last ?? 0) > bitmap.pixelsHigh / 2)
    }
}
