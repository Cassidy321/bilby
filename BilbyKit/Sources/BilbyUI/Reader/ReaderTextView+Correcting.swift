import AppKit
import SwiftUI

struct Editing {
    let place: Int
    let start: Int
    let tail: Int
    let original: NSAttributedString
    let attributes: [NSAttributedString.Key: Any]
}

extension ReaderTextView {
    private static let barGap: CGFloat = 7
    private static let boxOutset: CGFloat = 8

    var editedRange: NSRange? {
        guard let editing, let length = textStorage?.length else { return nil }
        return NSRange(location: editing.start, length: max(0, length - editing.tail - editing.start))
    }

    var editedSpot: (place: Int, offset: Int)? {
        guard let editing, let range = editedRange, let storage = textStorage else { return nil }
        let typed = storage.attributedSubstring(from: range).string as NSString
        let original = editing.original.string as NSString
        let shortest = min(typed.length, original.length)
        var same = 0
        while same < shortest, typed.character(at: same) == original.character(at: same) { same += 1 }
        var end = 0
        while end < shortest - same,
            typed.character(at: typed.length - 1 - end) == original.character(at: original.length - 1 - end)
        {
            end += 1
        }
        let cursor = min(max(0, selectedRange().location - editing.start), typed.length)
        let offset =
            cursor <= same ? cursor : cursor >= typed.length - end ? original.length - (typed.length - cursor) : same
        return (editing.place, min(max(0, offset), original.length))
    }

    func placeIndex(at point: CGPoint) -> Int? {
        let index = characterIndexForInsertion(at: point)
        guard let layout = transcript, let place = layout.placeIndex(at: index) ?? layout.placeIndex(at: index - 1)
        else { return nil }
        return frame(of: layout.places[place].range)?.insetBy(dx: 0, dy: -2).contains(point) == true ? place : nil
    }

    func correctable(at point: CGPoint) -> (Int, NSRange)? {
        let index = characterIndexForInsertion(at: point)
        guard let layout = transcript, let place = placeIndex(at: point), !layout.places[place].isRemoved
        else { return nil }
        let body = layout.places[place].body
        guard body.location <= index, index <= body.upperBound,
            frame(of: body)?.insetBy(dx: 0, dy: -2).contains(point) == true
        else { return nil }
        let word = selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord)
        return (place, word)
    }

    func putBack(at point: CGPoint) -> Int? {
        let index = characterIndexForInsertion(at: point)
        guard let storage = textStorage else { return nil }
        for index in [index, index - 1] where index >= 0 && index < storage.length {
            var range = NSRange()
            guard let place = storage.attribute(.putBack, at: index, effectiveRange: &range) as? Int,
                frame(of: range)?.contains(point) == true
            else { continue }
            return place
        }
        return nil
    }

    func correctedMark(at point: CGPoint) -> (place: Int, range: NSRange)? {
        guard engineTexts != nil, let layout = transcript, let place = placeIndex(at: point) else { return nil }
        let mark = layout.places[place].mark
        guard mark.length > 0, frame(of: mark)?.insetBy(dx: -3, dy: -3).contains(point) == true else { return nil }
        return (place, mark)
    }

    func isInEditedText(_ point: CGPoint) -> Bool {
        guard let range = editedRange, let box = frame(of: range) else { return false }
        return box.insetBy(dx: -Self.boxOutset, dy: -4).contains(point)
    }

    func beginEditing(_ place: Int, selecting range: NSRange?) {
        guard let layout = transcript, layout.places.indices.contains(place), let storage = textStorage else { return }
        let body = layout.places[place].body
        mark = nil
        pointAt(nil)
        namedHead = nil
        editing = Editing(
            place: place, start: body.location, tail: storage.length - body.upperBound,
            original: storage.attributedSubstring(from: body),
            attributes: storage.attributes(at: body.location, effectiveRange: nil))
        typing.removeAllActions()
        allowsUndo = true
        isEditable = true
        insertionPointColor = NSColor(resource: .focus)
        window?.makeFirstResponder(self)
        setSelectedRange(range ?? NSRange(location: body.upperBound, length: 0))
        drawing.editing = body
        correctionBar.rootView = AnyView(
            CorrectionBar(
                canHear: corrector?.canHear ?? false,
                hear: { [weak self] in self?.corrector?.hear() },
                cancel: { [weak self] in self?.corrector?.finish(keeping: false) },
                done: { [weak self] in self?.corrector?.finish(keeping: true) }))
        correctionBar.isHidden = false
        redrawText()
        placeBar()
        bringEditedTextIn()
    }

    func endEditing() -> (place: Int, typed: String, original: String)? {
        guard let editing, let range = editedRange, let storage = textStorage else { return nil }
        if hasMarkedText() { unmarkText() }
        let typed = storage.attributedSubstring(from: editedRange ?? range).string
        self.editing = nil
        isEditable = false
        allowsUndo = false
        typing.removeAllActions()
        storage.replaceCharacters(in: editedRange ?? range, with: editing.original)
        drawing.editing = nil
        correctionBar.isHidden = true
        correctionBar.rootView = AnyView(EmptyView())
        setSelectedRange(NSRange(location: editing.start, length: 0))
        redrawText()
        return (editing.place, typed, editing.original.string)
    }

    func placeBar() {
        guard let range = editedRange, let box = frame(of: range) else { return }
        correctionBar.layoutSubtreeIfNeeded()
        let size = correctionBar.intrinsicContentSize
        let right = textContainerOrigin.x + (textContainer?.size.width ?? box.width) + Self.boxOutset
        correctionBar.frame = CGRect(
            x: (right - size.width).rounded(), y: (box.maxY + Self.barGap + 2).rounded(), width: size.width,
            height: size.height)
    }

    private func bringEditedTextIn() {
        guard let range = editedRange, range.length > 0, let scrollView = enclosingScrollView,
            let box = frame(of: range)
        else { return }
        let shown = scrollView.contentView.bounds
        let room = shown.height - scrollView.contentInsets.bottom
        let cursor = min(max(selectedRange().location, range.location), range.upperBound - 1)
        let line = frame(of: NSRange(location: cursor, length: 1)) ?? box
        let bottom = box.maxY + Self.barGap + correctionBar.intrinsicContentSize.height + Spacing.space5
        var top = shown.minY
        if bottom > top + room { top = bottom - room }
        if line.minY - Spacing.space2 < top { top = line.minY - Spacing.space2 }
        guard top != shown.minY else { return }
        scroll(CGPoint(x: shown.minX, y: top))
    }

    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        guard editing != nil, let edited = editedRange else {
            return super.shouldChangeText(in: range, replacementString: replacementString)
        }
        guard edited.location <= range.location, range.upperBound <= edited.upperBound,
            replacementString?.contains(where: \.isNewline) != true
        else {
            NSSound.beep()
            return false
        }
        return super.shouldChangeText(in: range, replacementString: replacementString)
    }

    override func didChangeText() {
        super.didChangeText()
        guard let editing, let range = editedRange, let storage = textStorage else { return }
        if !hasMarkedText(), range.length > 0 {
            storage.setAttributes(editing.attributes, range: range)
        }
        typingAttributes = editing.attributes
        drawing.editing = range
        redrawText()
        placeBar()
    }

    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
    ) {
        guard let edited = editedRange else {
            return super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        }
        let kept = ranges.map { value in
            let range = value.rangeValue
            let start = min(max(range.location, edited.location), edited.upperBound)
            let end = min(max(range.upperBound, start), edited.upperBound)
            return NSValue(range: NSRange(location: start, length: end - start))
        }
        super.setSelectedRanges(kept, affinity: affinity, stillSelecting: stillSelecting)
        if let editing { typingAttributes = editing.attributes }
    }

    override func paste(_ sender: Any?) {
        guard editing != nil else { return super.paste(sender) }
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        insertText(flat, replacementRange: selectedRange())
    }

    override func doCommand(by selector: Selector) {
        guard editing != nil else { return super.doCommand(by: selector) }
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)),
            #selector(insertNewlineIgnoringFieldEditor(_:)):
            corrector?.finish(keeping: true)
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            corrector?.finish(keeping: false)
        case #selector(insertTab(_:)):
            corrector?.hear()
        case #selector(insertBacktab(_:)), #selector(insertTabIgnoringFieldEditor(_:)):
            break
        default:
            super.doCommand(by: selector)
        }
    }

    override func resignFirstResponder() -> Bool {
        let resigns = super.resignFirstResponder()
        if resigns, editing != nil { corrector?.finish(keeping: true) }
        return resigns
    }

    override var undoManager: UndoManager? {
        editing == nil ? super.undoManager : typing
    }

    @objc func undo(_ sender: Any?) {
        typing.undo()
    }

    @objc func redo(_ sender: Any?) {
        typing.redo()
    }

    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) || selector == #selector(redo(_:)) {
            return Thread.isMainThread && MainActor.assumeIsolated { editing != nil }
        }
        return super.responds(to: selector)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            (item as? NSMenuItem)?.title = typing.undoMenuItemTitle
            return editing != nil && typing.canUndo
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = typing.redoMenuItemTitle
            return editing != nil && typing.canRedo
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let storage = textStorage else { return false }
        let text = NSMutableString()
        for value in selectedRanges {
            storage.enumerateAttribute(.uncopied, in: value.rangeValue) { uncopied, range, _ in
                if uncopied == nil { text.append(storage.attributedSubstring(from: range).string) }
            }
        }
        pasteboard.clearContents()
        return pasteboard.setString(text as String, forType: .string)
    }
}
