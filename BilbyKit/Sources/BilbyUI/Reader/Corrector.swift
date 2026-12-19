import AppKit
import BilbyCore
import SwiftUI

@MainActor
final class Corrector {
    weak var reader: ReaderTextView?
    let meetings: MeetingsModel
    let playback: PlaybackModel
    let meeting: UUID
    private var startedOn: Date?
    private var engineText: PanelSession?

    init(meetings: MeetingsModel, playback: PlaybackModel, meeting: UUID) {
        self.meetings = meetings
        self.playback = playback
        self.meeting = meeting
    }

    var isOpen: Bool { reader?.editing != nil }

    var showsEngineText: Bool { engineText != nil }

    private var playsThisMeeting: Bool { playback.meeting?.id == meeting }

    var canHear: Bool { playsThisMeeting && playback.canPlay }

    func begin(at place: Int, selecting range: NSRange? = nil) {
        meetings.finishTyping()
        guard meetings.canCorrect(meeting), let reader, let layout = reader.transcript,
            layout.places.indices.contains(place), !layout.places[place].isRemoved
        else { return }
        if playsThisMeeting { playback.pause() }
        startedOn = meetings.text(of: meeting)?.transcript.createdAt
        reader.beginEditing(place, selecting: range)
        meetings.endTyping = { [weak self] in self?.finish(keeping: true) }
        meetings.isCorrecting = true
        meetings.announce(
            localized("Correcting. Tab plays the sentence again, Return finishes, Escape cancels"), .medium)
    }

    func finish(keeping: Bool) {
        guard let reader, let ended = reader.endEditing() else { return }
        meetings.endTyping = nil
        meetings.isCorrecting = false
        if playsThisMeeting, playback.sample != nil { playback.endSample() }
        let unchanged = Correction.cleaned(ended.typed) == Correction.cleaned(ended.original)
        if keeping, !unchanged {
            meetings.correct(ended.place, of: meeting, to: ended.typed, madeOn: startedOn)
        } else if !keeping, !unchanged {
            meetings.abandon(ended.place, of: meeting, typed: ended.typed, madeOn: startedOn)
            meetings.announce(localized("Correction cancelled"), .medium)
        }
        if let layout = meetings.text(of: meeting)?.layout { reader.show(layout) }
    }

    func close() {
        closeEngineText()
        finish(keeping: true)
    }

    func hear() {
        guard canHear, let reader, let spot = reader.editedSpot, let layout = reader.transcript else { return }
        if playback.sample != nil { return playback.endSample() }
        let passage = layout.passages[spot.place]
        let piece =
            passage.pieces.last { $0.state != .removed && $0.range.location <= spot.offset }
            ?? passage.pieces.first { $0.state != .removed }
        guard let piece else { return }
        playback.playSample(piece.start...piece.end, whole: true)
    }

    func restore(_ place: Int) {
        meetings.finishTyping()
        meetings.restore(place, of: meeting)
        if let layout = meetings.text(of: meeting)?.layout { reader?.show(layout) }
    }

    func showEngineText(at place: Int) {
        engineText?.end(keeping: true)
        meetings.finishTyping()
        guard let reader, let text = meetings.text(of: meeting) else { return }
        if reader.transcript?.version != text.layout.version { reader.show(text.layout) }
        let layout = text.layout
        guard layout.places.indices.contains(place), layout.places[place].isCorrected,
            let engine = text.engineText(of: place)
        else { return }
        let shown = layout.places[place]
        let canRestore = meetings.canCorrect(meeting)
        let note = canRestore || meetings.jobs[meeting] == nil ? nil : EngineTextView.duringTranscription
        reader.makeRoom(beside: shown.range, for: EngineTextView.height(of: engine))
        reader.layoutSubtreeIfNeeded()
        guard let window = reader.window, let anchor = reader.panelAnchor(of: shown.mark, beside: shown.range) else {
            return
        }
        let madeOn = text.transcript.createdAt
        let session = PanelSession(
            label: localized("Engine’s text"), takesTyping: false, anchor: anchor, floor: reader.panelFloor,
            parent: window
        ) { [weak self] _, byKeyboard in
            self?.endedEngineText(place, byKeyboard: byKeyboard)
        }
        session.setContent(
            EngineTextView(engine: text.engine.name, text: engine, canRestore: canRestore, note: note) {
                [weak self] in
                self?.restoreEngineText(place, madeOn: madeOn)
            } resized: { [weak session] height in
                session?.fit(height)
            })
        session.cancelOnEscape()
        if let edge = reader.columnEdge { session.stay(leftOf: edge) }
        session.closeOnClick { [weak reader] point in
            guard let reader else { return false }
            return reader.correctedMark(at: reader.convert(point, from: nil))?.place == place
        }
        engineText = session
        reader.engineTextPlace = place
        meetings.endTyping = { [weak session] in session?.end(keeping: true) }
        session.begin()
    }

    func showEngineTextAtPlayback() {
        guard let reader, let layout = reader.transcript else { return }
        let time = playsThisMeeting ? playback.currentPosition : 0
        let shown = layout.places.indices.filter { !layout.places[$0].isRemoved }
        let spoken = shown.last { (layout.places[$0].start ?? .infinity) <= time + 0.05 } ?? shown.first ?? 0
        let corrected = layout.places.indices.filter { layout.places[$0].isCorrected }
        guard let target = corrected.first(where: { $0 >= spoken }) ?? corrected.last else { return }
        showEngineText(at: target)
    }

    func closeEngineText() {
        engineText?.end(keeping: true)
    }

    func restoreEngineText(_ place: Int, madeOn transcript: Date? = nil) {
        engineText?.end(keeping: true, byKeyboard: true)
        meetings.restoreEngineText(place, of: meeting, madeOn: transcript)
        if let layout = meetings.text(of: meeting)?.layout { reader?.show(layout) }
    }

    private func endedEngineText(_ place: Int, byKeyboard: Bool) {
        engineText = nil
        meetings.endTyping = nil
        guard let reader else { return }
        reader.engineTextPlace = nil
        guard byKeyboard, let layout = reader.transcript, layout.places.indices.contains(place) else { return }
        reader.window?.makeFirstResponder(reader)
        reader.setSelectedRange(NSRange(location: layout.places[place].range.location, length: 0))
    }

    func correctAtPlayback() {
        guard let reader, let layout = reader.transcript else { return }
        if let place = reader.engineTextPlace { return begin(at: place) }
        let time = playsThisMeeting ? playback.currentPosition : 0
        let shown = layout.places.indices.filter { !layout.places[$0].isRemoved }
        let spoken = shown.last { (layout.places[$0].start ?? .infinity) <= time + 0.05 } ?? shown.first
        guard let spoken else { return }
        reader.showNow(layout.places[spoken].body)
        begin(at: spoken)
    }
}

struct CorrectionBar: View {
    let canHear: Bool
    let hear: () -> Void
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        HStack(spacing: Spacing.space1) {
            Button(action: hear) {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 8))
                        .accessibilityHidden(true)
                    Text("Hear It Again", bundle: .module)
                    key("Tab")
                }
            }
            .buttonStyle(.bilby(.quiet, size: .small))
            .disabled(!canHear)
            Button(action: cancel) {
                HStack(spacing: 6) {
                    Text("Cancel", bundle: .module)
                    key("esc")
                }
            }
            .buttonStyle(.bilby(.quiet, size: .small))
            Button(action: done) {
                HStack(spacing: 6) {
                    Text("Done", bundle: .module)
                    Text(verbatim: "↩")
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.bilby(.primary, size: .small))
        }
        .focusable(false)
        .padding(Spacing.space1)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.menu)
            shape.fill(Color(.bgPanel))
                .shadow(color: Color(.shadow), radius: 16, y: 12)
            shape.stroke(Color(.separator))
        }
        .fixedSize()
    }

    private func key(_ name: String) -> some View {
        Text(verbatim: name)
            .foregroundStyle(Color(.text3))
            .accessibilityHidden(true)
    }
}
