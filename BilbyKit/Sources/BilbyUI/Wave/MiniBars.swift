import AppKit
import SwiftUI

enum MiniBarsShape {
    static let weights: [Double] = [0.55, 0.9, 1, 0.7, 0.45]

    static func level(voice: Double?, call: Double?, isVoiceMuted: Bool) -> Double {
        let voice = isVoiceMuted ? nil : SoundLevel.normalized(voice)
        return max(voice ?? 0, SoundLevel.normalized(call) ?? 0)
    }

    static func heights(at level: Double) -> [CGFloat] {
        let level = SoundLevel.normalized(level) ?? 0
        return weights.map { MiniBarsSize.rest + (MiniBarsSize.tallest - MiniBarsSize.rest) * level * $0 }
    }
}

struct MiniBarsPace {
    private(set) var shown: Double?
    private var shownAt: Date?
    private var held: Double?
    private var latest = 0.0

    var due: Date? {
        guard let held, held != shown || latest != shown, let shownAt else { return nil }
        return shownAt.addingTimeInterval(WaveDrawing.reducedPeriod)
    }

    mutating func take(_ level: Double, at time: Date, reduceMotion: Bool) -> Double? {
        guard reduceMotion else {
            self = MiniBarsPace(shown: level, latest: level)
            return level
        }
        latest = level
        held = max(held ?? level, level)
        if shown != nil, let shownAt, (0..<WaveDrawing.reducedPeriod).contains(time.timeIntervalSince(shownAt)) {
            return nil
        }
        return show(at: time)
    }

    mutating func catchUp(at time: Date) -> Double? {
        guard let due, time >= due else { return nil }
        return show(at: time)
    }

    private mutating func show(at time: Date) -> Double {
        let level = held ?? latest
        shown = level
        shownAt = time
        held = latest == level ? nil : latest
        return level
    }
}

struct MiniBars: View {
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MiniBarLayers(level: level, reduceMotion: reduceMotion)
            .frame(width: MiniBarsSize.width, height: MiniBarsSize.tallest)
            .accessibilityHidden(true)
    }
}

private struct MiniBarLayers: NSViewRepresentable {
    let level: Double
    let reduceMotion: Bool

    func makeNSView(context: Context) -> MiniBarsView {
        MiniBarsView()
    }

    func updateNSView(_ view: MiniBarsView, context: Context) {
        view.show(level, reduceMotion: reduceMotion)
    }
}

final class MiniBarsView: NSView {
    private static let easing: TimeInterval = 0.08
    private let bars = MiniBarsShape.weights.map { _ in CALayer() }
    private var pace = MiniBarsPace()
    private var reduceMotion = false
    private var pending: Timer?
    private(set) var shownHeights = MiniBarsShape.heights(at: 0)

    var isWaiting: Bool { pending != nil }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: MiniBarsSize.width, height: MiniBarsSize.tallest))
        wantsLayer = true
        for bar in bars {
            bar.cornerRadius = MiniBarsSize.bar / 2
            layer?.addSublayer(bar)
        }
        paint()
        place(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
    }

    func show(_ level: Double, reduceMotion: Bool, at time: Date = .now) {
        self.reduceMotion = reduceMotion
        if let shown = pace.take(level, at: time, reduceMotion: reduceMotion) { draw(shown) }
        schedule()
    }

    func catchUp(at time: Date) {
        if let shown = pace.catchUp(at: time) { draw(shown) }
        schedule()
    }

    private func draw(_ level: Double) {
        let heights = MiniBarsShape.heights(at: level)
        guard heights != shownHeights else { return }
        shownHeights = heights
        place(animated: !reduceMotion && window != nil)
    }

    @objc private func fire() {
        let due = pending?.fireDate ?? .now
        pending = nil
        catchUp(at: max(.now, due))
    }

    private func schedule() {
        guard let due = pace.due, window != nil else {
            pending?.invalidate()
            pending = nil
            return
        }
        guard pending?.fireDate != due else { return }
        pending?.invalidate()
        let timer = Timer(
            fireAt: due, interval: 0, target: self, selector: #selector(fire), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        pending = timer
    }

    private func place(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(Self.easing)
        for (index, (bar, height)) in zip(bars, shownHeights).enumerated() {
            bar.frame = CGRect(
                x: CGFloat(index) * (MiniBarsSize.bar + MiniBarsSize.gap), y: (bounds.height - height) / 2,
                width: MiniBarsSize.bar, height: height)
        }
        CATransaction.commit()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let saffron = NSColor(resource: .saffron).cgColor
            for bar in bars { bar.backgroundColor = saffron }
        }
        CATransaction.commit()
    }
}

#Preview("Levels") {
    HStack(spacing: 24) {
        ForEach([0, 0.3, 0.7, 1], id: \.self) { level in
            MiniBars(level: level)
        }
    }
    .padding(24)
    .background(Color(.stage))
}
