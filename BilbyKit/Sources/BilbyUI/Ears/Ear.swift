import AppKit
import SwiftUI

struct Ear: NSViewRepresentable {
    let level: Double?
    let side: EarSide
    let size: EarsSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> EarView {
        EarView(side: side, size: size)
    }

    func updateNSView(_ view: EarView, context: Context) {
        view.show(level, reduceMotion: reduceMotion)
    }
}

final class EarView: NSView {
    private let side: EarSide
    private let size: EarsSize
    private let ear = CALayer()
    private var level: Double??

    var shownHeight: CGFloat { ear.bounds.height }

    init(side: EarSide, size: EarsSize) {
        self.side = side
        self.size = size
        super.init(frame: CGRect(x: 0, y: 0, width: size.width, height: size.maxHeight))
        wantsLayer = true
        ear.anchorPoint = CGPoint(x: 0.5, y: 0)
        ear.position = CGPoint(x: size.width / 2, y: 0)
        layer?.addSublayer(ear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paint()
        CATransaction.commit()
    }

    func show(_ next: Double?, reduceMotion: Bool) {
        guard level != next else { return }
        let height = EarMotion.height(level: next, size: size)
        let transition =
            level == nil ? nil : EarMotion.transition(from: shownHeight, to: height, reduceMotion: reduceMotion)
        level = next
        CATransaction.begin()
        CATransaction.setDisableActions(transition == nil)
        if let transition {
            CATransaction.setAnimationDuration(transition.duration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: transition.curve))
        }
        ear.bounds = CGRect(x: 0, y: 0, width: size.width, height: height)
        ear.cornerRadius = min(size.width, height) / 2
        ear.setAffineTransform(CGAffineTransform(rotationAngle: -EarMotion.tilt(level: next, side: side).radians))
        paint()
        CATransaction.commit()
    }

    private func paint() {
        let isMissing = level.flatMap { $0 } == nil
        ear.borderWidth = isMissing ? 0 : 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ear.backgroundColor = (isMissing ? NSColor(size.flatColor) : NSColor(resource: .saffron)).cgColor
            ear.borderColor = NSColor(resource: .accentBorder).cgColor
        }
    }
}
