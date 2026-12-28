import AppKit
import BilbyCore
import Foundation
import Testing

@testable import BilbyUI

@MainActor
struct CorrectionViewTests {
    private let transcript = Transcript(
        createdAt: .now, engine: EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m"),
        timing: .segment,
        segments: [
            Segment(start: 0, end: 3, speaker: "a", text: "Premier passage."),
            Segment(start: 9, end: 12, speaker: "a", text: "On attend la réponse de Mao."),
            Segment(start: 13, end: 14, speaker: "b", text: "D’accord."),
        ])

    private func reader(_ text: TranscriptText) -> (ReaderTextView, NSWindow) {
        let view = ReaderTextView(usingTextLayoutManager: true)
        view.configure()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView = view
        view.show(text.layout)
        return (view, window)
    }

    private var text: TranscriptText {
        TranscriptText(transcript, edits: Edits(transcriptCreatedAt: transcript.createdAt))
    }

    @Test func onlyTheEditedParagraphChangesAndEndingGivesBackTheEngineText() throws {
        let text = text
        let (view, _) = reader(text)
        let body = text.layout.places[1].body

        view.beginEditing(1, selecting: NSRange(location: body.location + 24, length: 3))
        view.selectAll(nil)
        #expect(view.selectedRange() == body)
        view.insertText("On attend Mahaut.", replacementRange: view.selectedRange())

        let shown = try #require(view.textStorage?.string)
        #expect(shown.contains("Premier passage."))
        #expect(shown.contains("On attend Mahaut."))
        #expect(shown.contains("D’accord."))
        let ended = try #require(view.endEditing())
        #expect(ended.place == 1)
        #expect(ended.typed == "On attend Mahaut.")
        #expect(view.textStorage?.isEqual(to: text.layout.text) == true)
        #expect(!view.isEditable)
    }

    @Test func aLineBreakOrAnEditOutsideTheParagraphIsRefused() {
        let text = text
        let (view, _) = reader(text)
        let body = text.layout.places[1].body
        view.beginEditing(1, selecting: nil)

        #expect(!view.shouldChangeText(in: NSRange(location: body.location, length: 1), replacementString: "a\nb"))
        #expect(!view.shouldChangeText(in: NSRange(location: 0, length: 1), replacementString: "x"))
        #expect(view.shouldChangeText(in: NSRange(location: body.location, length: 2), replacementString: "Il"))
    }

    @Test func undoWhileEditingTakesBackTheTypingOnly() {
        let text = text
        let (view, _) = reader(text)

        #expect(!view.responds(to: #selector(ReaderTextView.undo(_:))))
        view.beginEditing(1, selecting: nil)
        #expect(view.responds(to: #selector(ReaderTextView.undo(_:))))
        #expect(view.undoManager === view.typing)
        _ = view.endEditing()
        #expect(!view.responds(to: #selector(ReaderTextView.undo(_:))))
    }

    @Test func theMarkIsHiddenWhileEditing() {
        let text = text
        let (view, _) = reader(text)
        view.beginEditing(1, selecting: nil)

        view.mark = Mark(ranges: [text.layout.places[2].body], word: nil)

        #expect(view.mark == nil)
    }

    @Test func theWholeEditingBoxIsDrawn() throws {
        let text = text
        let (view, _) = reader(text)
        view.beginEditing(1, selecting: nil)
        let manager = try #require(view.textLayoutManager)
        var boxes = 0

        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: .ensuresLayout) {
            guard let fragment = $0 as? TranscriptFragment,
                let box = fragment.editingBox(around: text.layout.places[1].body)
            else { return true }
            boxes += 1
            #expect(fragment.renderingSurfaceBounds.contains(box.insetBy(dx: -2, dy: -2)))
            return true
        }

        #expect(boxes == 1)
    }

    @Test func aCorrectionReplacesItsParagraphInPlace() throws {
        let before = text
        let (view, _) = reader(before)
        let edits = Edits(transcriptCreatedAt: transcript.createdAt).correcting(1, to: "On attend Mahaut.")
        let after = before.corrected(edits)
        let storage = try #require(view.textStorage)
        let kept = storage.attributedSubstring(from: before.layout.places[0].range)

        view.show(after.layout)

        #expect(storage.isEqual(to: after.layout.text))
        #expect(storage.attributedSubstring(from: after.layout.places[0].range).isEqual(to: kept))
        #expect(view.transcript?.version == after.layout.version)
    }

    @Test func twoChangesTheViewHasNotSeenAreStillReplacedInPlace() throws {
        let before = text
        let (view, _) = reader(before)
        view.mark = Mark(ranges: [before.layout.places[2].body], word: nil)
        let once = before.corrected(Edits(transcriptCreatedAt: transcript.createdAt).correcting(1, to: "Un."))
        let twice = once.corrected(
            Edits(transcriptCreatedAt: transcript.createdAt).correcting(1, to: "Un.").correcting(0, to: ""))

        view.show(twice.layout)

        #expect(view.textStorage?.isEqual(to: twice.layout.text) == true)
        let mark = try #require(view.mark)
        #expect((view.string as NSString).substring(with: mark.ranges[0]) == "D’accord.")
    }

    @Test func copyingASelectionLeavesOutTheCorrectedMarkAndTheRemovedLine() throws {
        let edits = Edits(transcriptCreatedAt: transcript.createdAt).correcting(1, to: "On attend Mahaut.")
            .correcting(0, to: "")
        let text = TranscriptText(transcript, edits: edits)
        let (view, _) = reader(text)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))

        view.setSelectedRange(NSRange(location: 0, length: text.layout.text.length))
        #expect(view.writeSelection(to: pasteboard, types: [.string]))

        let copied = try #require(pasteboard.string(forType: .string))
        #expect(copied.contains("On attend Mahaut."))
        #expect(!copied.contains(TranscriptLayout.correctedWord))
        #expect(!copied.contains(localized("Passage removed")))
        pasteboard.releaseGlobally()
    }

    @Test func theRemovedLineCanBePutBackByItsLink() throws {
        let edits = Edits(transcriptCreatedAt: transcript.createdAt).correcting(0, to: "")
        let text = TranscriptText(transcript, edits: edits)
        let storage = NSAttributedString(attributedString: text.layout.text)
        let range = (storage.string as NSString).range(of: localized("Put Back"))

        #expect(storage.attribute(.putBack, at: range.location, effectiveRange: nil) as? Int == 0)
        #expect(text.layout.places[0].isRemoved)
        #expect(text.layout.places[1].canStartHere == false)
    }
}
