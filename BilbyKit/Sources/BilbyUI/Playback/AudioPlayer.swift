import AVFoundation
import os

@MainActor
protocol AudioPlayback: AnyObject {
    var position: TimeInterval { get }
    var ticked: ((TimeInterval) -> Void)? { get set }
    var stopped: ((AudioStop) -> Void)? { get set }

    func load(_ file: URL) async throws -> TimeInterval
    func play(from start: TimeInterval, at rate: Double)
    func change(rate: Double)
    func change(gain: Double)
    func pause()
    func unload()
}

enum AudioStop {
    case ended
    case failed
}

enum AudioPlayerError: Error {
    case notPlayable
}

@MainActor
final class AudioPlayer: AudioPlayback {
    private static let timescale: CMTimeScale = 44_100

    var ticked: ((TimeInterval) -> Void)?
    var stopped: ((AudioStop) -> Void)?
    private(set) var player: AVPlayer?
    private var ticks: Any?
    private var endings: [any NSObjectProtocol] = []
    private var target: TimeInterval?
    private var jumps = 0
    private var gain: Float = 1

    var position: TimeInterval {
        target ?? player?.currentTime().seconds ?? 0
    }

    func load(_ file: URL) async throws -> TimeInterval {
        unload()
        let asset = AVURLAsset(url: file)
        let (isPlayable, duration) = try await asset.load(.isPlayable, .duration)
        guard isPlayable else { throw AudioPlayerError.notPlayable }
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        player.volume = gain
        self.player = player
        ticks = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 1), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        endings = [
            follow(AVPlayerItem.didPlayToEndTimeNotification, of: item, as: .ended),
            follow(AVPlayerItem.failedToPlayToEndTimeNotification, of: item, as: .failed),
        ]
        return duration.seconds
    }

    func play(from start: TimeInterval, at rate: Double) {
        guard let player else { return }
        jumps += 1
        target = start
        let jump = jumps
        player.seek(
            to: CMTime(seconds: start, preferredTimescale: Self.timescale), toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in self?.landed(jump) }
        }
        player.rate = Float(rate)
    }

    func change(rate: Double) {
        player?.rate = Float(rate)
    }

    func change(gain: Double) {
        self.gain = Float(gain)
        player?.volume = self.gain
    }

    func pause() {
        player?.pause()
    }

    func unload() {
        player?.pause()
        if let ticks { player?.removeTimeObserver(ticks) }
        endings.forEach(NotificationCenter.default.removeObserver)
        ticks = nil
        endings = []
        target = nil
        player = nil
    }

    private func follow(_ name: Notification.Name, of item: AVPlayerItem, as stop: AudioStop) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopped?(stop) }
        }
    }

    private func landed(_ jump: Int) {
        if jump == jumps { target = nil }
    }

    private func tick(_ seconds: TimeInterval) {
        if target == nil, seconds.isFinite { ticked?(seconds) }
    }
}
