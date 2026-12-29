import AppKit
import SwiftUI

struct PlayerTrack: NSViewRepresentable {
    struct Shown: Equatable {
        var position: TimeInterval
        var length: TimeInterval
        var rate: Double
        var gaps: [ClosedRange<TimeInterval>]
    }

    let playback: PlaybackModel
    let shown: Shown
    let hover: (TimeInterval?) -> Void

    func makeNSView(context: Context) -> PlayerTrackView {
        PlayerTrackView(playback: playback, hover: hover)
    }

    func updateNSView(_ view: PlayerTrackView, context: Context) {
        view.show(shown)
    }

    nonisolated static func x(of time: TimeInterval, length: TimeInterval, width: CGFloat) -> CGFloat {
        guard length > 0 else { return 0 }
        return min(max(time / length, 0), 1) * width
    }

    nonisolated static func dashes(
        for gap: ClosedRange<TimeInterval>, length: TimeInterval, width: CGFloat
    ) -> ClosedRange<CGFloat> {
        let start = x(of: gap.lowerBound, length: length, width: width)
        let end = x(of: gap.upperBound, length: length, width: width)
        let period = PlayerSize.dash * 2
        let count = max(2, ((end - start + PlayerSize.dash) / period).rounded())
        let size = count * period - PlayerSize.dash
        let shift = max(0, min(start, width - size))
        return shift...(shift + size)
    }

    nonisolated static func time(at x: CGFloat, length: TimeInterval, width: CGFloat) -> TimeInterval {
        guard width > 0 else { return 0 }
        return min(max(x / width, 0), 1) * length
    }
}

final class PlayerTrackView: NSView {
    private static let refresh = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 15)
    private static let visibleSpeed: CGFloat = 0.5
    private static let visibleStep: CGFloat = 0.25

    private let playback: PlaybackModel
    private let hover: (TimeInterval?) -> Void
    private let bar = CALayer()
    private let groove = CALayer()
    private let played = CALayer()
    private let holes = CALayer()
    private let knob = CALayer()
    private var shown = PlayerTrack.Shown(position: 0, length: 0, rate: 0, gaps: [])
    private var isHovered = false
    private var following: CADisplayLink?

    var playhead: CGFloat { knob.position.x - PlayerSize.trackInset }

    private var width: CGFloat { max(0, bounds.width - PlayerSize.trackInset * 2) }

    init(playback: PlaybackModel, hover: @escaping (TimeInterval?) -> Void) {
        self.playback = playback
        self.hover = hover
        super.init(frame: .zero)
        wantsLayer = true
        bar.masksToBounds = true
        played.anchorPoint = CGPoint(x: 0, y: 0.5)
        knob.bounds = CGRect(x: 0, y: 0, width: PlayerSize.knob, height: PlayerSize.knob)
        knob.cornerRadius = knob.bounds.width / 2
        for part in [groove, played, holes] { bar.addSublayer(part) }
        layer?.addSublayer(bar)
        layer?.addSublayer(knob)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(_ next: PlayerTrack.Shown) {
        guard next != shown else { return }
        let redrawsGaps = next.gaps != shown.gaps || next.length != shown.length
        shown = next
        withoutAnimation {
            if redrawsGaps { drawGaps() }
            movePlayhead()
        }
        followSound()
    }

    override func layout() {
        super.layout()
        withoutAnimation(draw)
        followSound()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        withoutAnimation(draw)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followSound()
    }

    private func followSound() {
        let moves = shown.rate > 0 && shown.length > 0 && width * shown.rate / shown.length > Self.visibleSpeed
        guard window != nil, moves else {
            following?.invalidate()
            following = nil
            return
        }
        guard following == nil else { return }
        let link = displayLink(target: self, selector: #selector(soundMoved))
        link.preferredFrameRateRange = Self.refresh
        link.add(to: .main, forMode: .common)
        following = link
    }

    @objc func soundMoved() {
        let x = PlayerTrack.x(of: playback.currentPosition, length: shown.length, width: width)
        if abs(x - playhead) >= Self.visibleStep { withoutAnimation(movePlayhead) }
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func draw() {
        let height = isHovered ? PlayerSize.hoveredTrack : PlayerSize.track
        bar.frame = CGRect(x: PlayerSize.trackInset, y: bounds.midY - height / 2, width: width, height: height)
        bar.cornerRadius = height / 2
        groove.frame = bar.bounds
        holes.frame = bar.bounds
        effectiveAppearance.performAsCurrentDrawingAppearance {
            groove.backgroundColor = NSColor.playerTrack.cgColor
            played.backgroundColor = NSColor(resource: .saffron).cgColor
            knob.backgroundColor = NSColor(resource: .switchKnob).cgColor
        }
        drawGaps()
        movePlayhead()
    }

    private func drawGaps() {
        holes.sublayers = shown.gaps.map { gap in
            let dashes = PlayerTrack.dashes(for: gap, length: shown.length, width: width)
            let line = CGMutablePath()
            line.move(to: CGPoint(x: 0, y: holes.bounds.midY))
            line.addLine(to: CGPoint(x: dashes.upperBound - dashes.lowerBound, y: holes.bounds.midY))
            let hole = CAShapeLayer()
            hole.frame = CGRect(
                x: dashes.lowerBound, y: 0, width: dashes.upperBound - dashes.lowerBound, height: holes.bounds.height)
            hole.path = line
            hole.lineWidth = PlayerSize.dash
            hole.lineDashPattern = [NSNumber(value: PlayerSize.dash), NSNumber(value: PlayerSize.dash)]
            effectiveAppearance.performAsCurrentDrawingAppearance {
                hole.backgroundColor = NSColor(resource: .stage).cgColor
                hole.strokeColor = NSColor(resource: .stageWarn).cgColor
            }
            return hole
        }
    }

    private func movePlayhead() {
        let position = shown.rate > 0 ? playback.currentPosition : shown.position
        let x = PlayerTrack.x(of: position, length: shown.length, width: width)
        played.isHidden = x == 0
        played.position = CGPoint(x: 0, y: bar.bounds.midY)
        played.bounds = CGRect(x: 0, y: 0, width: x, height: bar.bounds.height)
        knob.position = CGPoint(x: PlayerSize.trackInset + x, y: bounds.midY)
    }

    private func time(of event: NSEvent) -> TimeInterval {
        PlayerTrack.time(
            at: convert(event.locationInWindow, from: nil).x - PlayerSize.trackInset, length: shown.length, width: width
        )
    }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        withoutAnimation(draw)
    }

    override func mouseDown(with event: NSEvent) {
        playback.scrubbed = time(of: event)
    }

    override func mouseDragged(with event: NSEvent) {
        playback.scrubbed = time(of: event)
    }

    override func mouseUp(with event: NSEvent) {
        let time = time(of: event)
        playback.scrubbed = nil
        playback.move(to: time)
        let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
        setHovered(isInside)
        hover(isInside ? time : nil)
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
        hover(time(of: event))
    }

    override func mouseMoved(with event: NSEvent) {
        hover(time(of: event))
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        hover(nil)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func isAccessibilityEnabled() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .slider }

    override func accessibilityLabel() -> String? { localized("Position") }

    override func accessibilityValue() -> Any? {
        PlaybackText.spokenPosition(playback.position, of: playback.length)
    }

    override func accessibilityPerformIncrement() -> Bool {
        take(.forward)
    }

    override func accessibilityPerformDecrement() -> Bool {
        take(.back)
    }

    private func take(_ command: PlaybackCommand) -> Bool {
        playback.perform(command)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}

extension NSColor {
    static let playerTrack = playerLine(opacity: 0.2)
    static let playerOutline = playerLine(opacity: 0.22)

    private static func playerLine(opacity: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var line = NSColor(resource: .onStage)
            appearance.performAsCurrentDrawingAppearance {
                let separator = NSColor(resource: .stageSeparator).usingColorSpace(.sRGB)
                line = line.withAlphaComponent(max(opacity, separator?.alphaComponent ?? 0))
            }
            return line
        }
    }
}
