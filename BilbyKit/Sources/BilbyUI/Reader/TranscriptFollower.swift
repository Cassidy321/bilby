import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class TranscriptFollower {
    private static let slack: TimeInterval = 0.05
    private static let shortestWait: TimeInterval = 0.03

    private(set) var away: VerticalEdge?
    @ObservationIgnored weak var reader: ReaderTextView?
    @ObservationIgnored private var follows = true
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var waiting: Task<Void, Never>?
    private let playback: PlaybackModel
    private let meeting: UUID

    init(playback: PlaybackModel, meeting: UUID) {
        self.playback = playback
        self.meeting = meeting
    }

    private var isPlaying: Bool { playback.isPlaying && playback.meeting?.id == meeting }

    func update() {
        waiting?.cancel()
        waiting = nil
        guard let reader, playback.meeting?.id == meeting else { return }
        let time = playback.currentPosition + Self.slack
        isStarted = isStarted || playback.isPlaying || playback.position > 0
        let mark = isStarted ? reader.timeline?.mark(at: time) : nil
        if mark != reader.mark {
            reader.mark = mark
            follow()
        }
        pointBack()
        guard playback.isSounding, let next = reader.timeline?.nextChange(after: time) else { return }
        let wait = max(Self.shortestWait, (next - time) / playback.rate)
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.update() }
        }
    }

    func played() {
        isStarted = true
        follows = true
        update()
        follow()
        pointBack()
    }

    func moved() {
        isStarted = true
        follows = true
        update()
        bringBack()
    }

    func scrolledByHand() {
        guard isPlaying, let mark = reader?.mark else { return }
        follows = reader?.edge(hiding: mark.focus) == nil
        pointBack()
    }

    func comeBack() {
        guard let reader else { return }
        follows = true
        reader.setSelectedRange(NSRange(location: reader.selectedRange().location, length: 0))
        reader.window?.makeFirstResponder(reader)
        bringBack()
    }

    private func follow() {
        guard isPlaying, follows, let reader, !reader.isBusy, let mark = reader.mark else { return }
        reader.bringIn(mark.focus)
    }

    private func bringBack() {
        if let mark = reader?.mark { reader?.bringIn(mark.focus) }
        pointBack()
    }

    private func pointBack() {
        guard let reader else { return }
        let isLeftBehind = isPlaying && playback.sample == nil && (!follows || reader.isBusy)
        let edge = isLeftBehind ? reader.mark.flatMap { reader.edge(hiding: $0.focus) } : nil
        if edge != away { away = edge }
    }
}

struct FollowPlayback: View {
    private struct Beat: Equatable {
        let meeting: UUID?
        let position: TimeInterval
        let isPlaying: Bool
        let isSounding: Bool
        let rate: Double
        let moves: Int
    }

    let playback: PlaybackModel
    let follower: TranscriptFollower

    private var beat: Beat {
        Beat(
            meeting: playback.meeting?.id, position: playback.position, isPlaying: playback.isPlaying,
            isSounding: playback.isSounding, rate: playback.rate, moves: playback.moves)
    }

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: beat, initial: true) { before, now in
                if now.moves != before.moves {
                    follower.moved()
                } else if now.isPlaying, !before.isPlaying {
                    follower.played()
                } else {
                    follower.update()
                }
            }
    }
}

struct BackToPlayback: View {
    let follower: TranscriptFollower

    var body: some View {
        if let edge = follower.away {
            Button(action: follower.comeBack) {
                HStack(spacing: 7) {
                    Image(systemName: edge == .top ? "arrow.up" : "arrow.down")
                        .icon(IconSize.checkmark, weight: .semibold)
                    Text("Back to Playback", bundle: .module)
                }
            }
            .buttonStyle(.floating)
        }
    }
}
