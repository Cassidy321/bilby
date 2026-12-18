import AppKit
import BilbyCore
import BilbyStorage
import Foundation
import Observation
import os

struct PlayableMeeting: Equatable {
    let id: UUID
    let length: TimeInterval
    let isDeleted: Bool
}

extension MeetingsModel {
    var playable: PlayableMeeting? { shownMeeting.flatMap(playable) }

    func playable(_ meeting: Meeting) -> PlayableMeeting? {
        guard meeting.duration > 0, jobs[meeting.id].map({ $0.work == .transcribing }) ?? true else { return nil }
        return PlayableMeeting(id: meeting.id, length: meeting.duration, isDeleted: meeting.isDeleted)
    }
}

@MainActor
@Observable
public final class PlaybackModel {
    enum Audio {
        case loading
        case ready
        case missing
        case unreadable
    }

    static let step: TimeInterval = 5
    static let volumeStep = 0.1
    private static let endMargin: TimeInterval = 0.05
    private static let passageRestart: TimeInterval = 1.5

    private(set) var meeting: PlayableMeeting?
    private(set) var audio = Audio.loading
    private(set) var isPlaying = false
    private(set) var position: TimeInterval = 0
    private(set) var length: TimeInterval = 0
    private(set) var rate: Double = 1
    private(set) var volume: Double
    private(set) var moves = 0
    var scrubbed: TimeInterval?
    private let meetings: MeetingsModel
    private let player: any AudioPlayback
    @ObservationIgnored private var loading: Task<Void, Never>?
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "playback")

    init(meetings: MeetingsModel, player: any AudioPlayback) {
        self.meetings = meetings
        self.player = player
        volume = meetings.playbackMemory.volume
        player.change(gain: Self.gain(of: volume))
        player.ticked = { [weak self] in self?.follow($0) }
        player.stopped = { [weak self] in self?.stopped($0) }
        meetings.recordingStarts = { [weak self] in self?.giveWayToRecording() }
    }

    public convenience init(meetings: MeetingsModel) {
        self.init(meetings: meetings, player: AudioPlayer())
    }

    var shownPosition: TimeInterval { scrubbed ?? position }

    var isMoving: Bool { isSounding && scrubbed == nil }

    var isSounding: Bool { isPlaying && audio == .ready }

    var isBlockedByRecording: Bool { meetings.recordingInProgress != nil }

    var canPlay: Bool {
        guard meeting != nil, !isBlockedByRecording else { return false }
        return audio == .loading || audio == .ready
    }

    func open(_ next: PlayableMeeting?) {
        guard next != meeting else { return }
        close()
        guard let next else { return }
        meeting = next
        length = next.length
        position = min(meetings.playbackMemory.position(of: next.id), next.length)
        rate = meetings.playbackMemory.rate(of: next.id)
        loading = Task { await load(next) }
    }

    func close() {
        pause()
        loading?.cancel()
        loading = nil
        player.unload()
        meeting = nil
        scrubbed = nil
        position = 0
        length = 0
        rate = 1
        audio = .loading
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard canPlay, !isPlaying else { return }
        if position >= length - Self.endMargin { position = 0 }
        isPlaying = true
        startSound()
    }

    func play(from time: TimeInterval) {
        move(to: min(time, length - Self.endMargin * 2))
        play()
    }

    func pause() {
        if isPlaying { stop(at: currentPosition) }
    }

    private func giveWayToRecording() {
        scrubbed = nil
        pause()
    }

    func perform(_ command: PlaybackCommand) {
        switch command {
        case .toggle: toggle()
        case .back: move(by: -Self.step)
        case .forward: move(by: Self.step)
        case .previousPassage:
            step { starts, now in
                let current = starts.last { $0 <= now + Self.endMargin }
                if let current, now - current > Self.passageRestart { return current }
                return starts.last { $0 < current ?? now } ?? current
            }
        case .nextPassage: step { starts, now in starts.first { $0 > now + Self.endMargin } }
        }
    }

    func can(_ command: PlaybackCommand) -> Bool {
        switch command {
        case .toggle, .back, .forward: canPlay
        case .previousPassage, .nextPassage: passages?.isEmpty == false
        }
    }

    private var passages: [Passage]? {
        meeting.flatMap { meetings.text(of: $0.id) }?.passages.filter { $0.start != nil }
    }

    private func step(to choose: ([TimeInterval], TimeInterval) -> TimeInterval?) {
        guard let passages, let start = choose(passages.compactMap(\.start), currentPosition) else { return }
        go(to: start)
        guard !isPlaying, let passage = passages.first(where: { $0.start == start }) else { return }
        meetings.announce(localized("\(passage.spokenHead): \(passage.text)"), .medium)
    }

    func move(by seconds: TimeInterval) {
        move(to: currentPosition + seconds)
    }

    func move(to time: TimeInterval) {
        if canPlay { go(to: time) }
    }

    private func go(to time: TimeInterval) {
        moves += 1
        position = min(max(time, 0), length)
        if isPlaying, position >= length {
            stop(at: length)
        } else if isPlaying {
            startSound()
        } else {
            remember()
        }
    }

    func change(rate: Double) {
        guard let id = keptMeeting, rate != self.rate else { return }
        position = currentPosition
        self.rate = rate
        meetings.playbackMemory.keep(rate: rate, of: id)
        if isSounding { player.change(rate: rate) }
    }

    func change(volume: Double) {
        let volume = (min(max(volume, 0), 1) * 100).rounded() / 100
        guard volume != self.volume else { return }
        self.volume = volume
        meetings.playbackMemory.keep(volume: volume)
        player.change(gain: Self.gain(of: volume))
    }

    func change(volumeBy steps: Int) {
        change(volume: volume + Double(steps) * Self.volumeStep)
    }

    nonisolated static func gain(of volume: Double) -> Double {
        volume * volume
    }

    var currentPosition: TimeInterval {
        isSounding ? min(max(player.position, 0), length) : position
    }

    private func load(_ meeting: PlayableMeeting) async {
        await meetings.diskWorkDone(for: meeting.id)
        let file = await meetings.store.audioToPlay(for: meeting.id)
        guard !Task.isCancelled else { return }
        guard let file else { return cannotPlay(.missing) }
        do {
            let duration = try await player.load(file)
            guard !Task.isCancelled else { return }
            if duration.isFinite, duration > 0 { length = duration }
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Audio not opened: \(String(describing: type(of: error)), privacy: .public)")
            return cannotPlay(.unreadable)
        }
        position = min(position, length)
        audio = .ready
        startSound()
    }

    private func startSound() {
        if isSounding { player.play(from: position, at: rate) }
    }

    private func cannotPlay(_ reason: Audio) {
        isPlaying = false
        scrubbed = nil
        audio = reason
    }

    private func follow(_ time: TimeInterval) {
        if isPlaying { position = min(time, length) }
    }

    private func stopped(_ stop: AudioStop) {
        guard isPlaying else { return }
        switch stop {
        case .ended:
            self.stop(at: length)
        case .failed:
            pause()
            cannotPlay(.unreadable)
        }
    }

    private func stop(at time: TimeInterval) {
        position = time
        isPlaying = false
        player.pause()
        remember()
    }

    private func remember() {
        if let id = keptMeeting { meetings.playbackMemory.keep(position, of: id) }
    }

    private var keptMeeting: UUID? {
        guard let id = meeting?.id, meetings.meeting(id) != nil || meetings.deletedMeeting(id) != nil else {
            return nil
        }
        return id
    }
}
