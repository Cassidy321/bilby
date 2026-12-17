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
    private static let visibleStep: CGFloat = 0.5

    private let playback: PlaybackModel
    private let hover: (TimeInterval?) -> Void
    private let bar = CALayer()
    private let groove = CALayer()
    private let played = CALayer()
    private let holes = CALayer()
    private let knob = CALayer()
    private var shown = PlayerTrack.Shown(position: 0, length: 0, rate: 0, gaps: [])
    private var isHovered = false

    private var width: CGFloat { max(0, bounds.width - PlayerSize.trackInset * 2) }

    init(playback: PlaybackModel, hover: @escaping (TimeInterval?) -> Void) {
        self.playback = playback
        self.hover = hover
        super.init(frame: .zero)
        wantsLayer = true
        bar.masksToBounds = true
        bar.cornerRadius = 3
        played.anchorPoint = CGPoint(x: 0, y: 0.5)
        played.borderWidth = 1
        knob.bounds = CGRect(x: 0, y: 0, width: PlayerSize.knob + 4, height: PlayerSize.knob + 4)
        knob.cornerRadius = knob.bounds.width / 2
        knob.borderWidth = 2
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
    }

    override func layout() {
        super.layout()
        withoutAnimation(draw)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        withoutAnimation(draw)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        withoutAnimation(movePlayhead)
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
        groove.frame = bar.bounds
        holes.frame = bar.bounds
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        groove.opacity = isDark ? 1 : Float(BarTrack.lightOpacity)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            groove.backgroundColor = NSColor(resource: .track).cgColor
            played.backgroundColor = NSColor(resource: .saffron).cgColor
            played.borderColor = NSColor(resource: .accentBorder).cgColor
            knob.backgroundColor = NSColor(resource: .text).cgColor
            knob.borderColor = NSColor.playerSurface.cgColor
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
                hole.backgroundColor = NSColor.playerSurface.cgColor
                hole.strokeColor = NSColor(resource: .warnInk).cgColor
            }
            return hole
        }
    }

    private func movePlayhead() {
        let x = PlayerTrack.x(of: shown.position, length: shown.length, width: width)
        let left = shown.length - shown.position
        let moves = shown.rate > 0 && left > 0
        played.removeAllAnimations()
        knob.removeAllAnimations()
        played.isHidden = x == 0 && !moves
        played.position = CGPoint(x: 0, y: bar.bounds.midY)
        played.bounds = CGRect(x: 0, y: 0, width: x, height: bar.bounds.height)
        knob.position = CGPoint(x: PlayerSize.trackInset + x, y: bounds.midY)
        guard moves, width * shown.rate / shown.length > Self.visibleStep else { return }
        animate(played, "bounds.size.width", from: x, to: width, lasting: left / shown.rate)
        animate(
            knob, "position.x", from: PlayerSize.trackInset + x, to: PlayerSize.trackInset + width,
            lasting: left / shown.rate)
    }

    private func animate(
        _ layer: CALayer, _ key: String, from start: CGFloat, to end: CGFloat, lasting duration: TimeInterval
    ) {
        let travel = CABasicAnimation(keyPath: key)
        travel.fromValue = start
        travel.toValue = end
        travel.duration = duration
        travel.timingFunction = CAMediaTimingFunction(name: .linear)
        travel.preferredFrameRateRange = Self.refresh
        layer.add(travel, forKey: key)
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
    static let playerSurface = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(resource: .bgRaised) : NSColor(resource: .bgPanel)
    }
}
