import AppKit
import SwiftUI

struct Wave: View {
    let history: WaveHistory
    var isInCall = true
    var isVoiceMuted = false
    var isAtRest = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WaveLayers(history: history, isAtRest: isAtRest, reduceMotion: reduceMotion)
            .frame(height: WaveSize.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Levels", bundle: .module))
            .accessibilityValue(
                SoundLevel.spoken(
                    voice: history.latest.voice, call: history.latest.call, isInCall: isInCall,
                    isVoiceMuted: isVoiceMuted)
            )
            .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct WaveLayers: NSViewRepresentable {
    let history: WaveHistory
    let isAtRest: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> WaveView {
        WaveView()
    }

    func updateNSView(_ view: WaveView, context: Context) {
        view.show(history, isAtRest: isAtRest, reduceMotion: reduceMotion)
    }
}

final class WaveView: NSView {
    private let strip = CALayer()
    private let line = CALayer()
    private let fade = CAGradientLayer()
    private let callQuiet = CAShapeLayer()
    private let callLoud = CAShapeLayer()
    private let voiceQuiet = CAShapeLayer()
    private let voiceLoud = CAShapeLayer()
    private var history = WaveHistory()
    private var isAtRest = false
    private var reduceMotion = false
    private var shownSlot: Int?
    private var timer: Timer?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.colors = [CGColor.clear, CGColor.black]
        layer?.mask = fade
        layer?.addSublayer(line)
        layer?.addSublayer(strip)
        for shape in [callQuiet, callLoud, voiceQuiet, voiceLoud] { strip.addSublayer(shape) }
        callQuiet.opacity = WaveDrawing.quietOpacity
        voiceQuiet.opacity = WaveDrawing.quietOpacity
        voiceLoud.shadowOpacity = 0.5
        voiceLoud.shadowRadius = WaveSize.glow
        voiceLoud.shadowOffset = .zero
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var isMoving: Bool { !reduceMotion }

    var isSliding: Bool { isMoving && !history.isStopped && !history.isEmpty }

    var isShown: Bool { window?.occlusionState.contains(.visible) == true }

    func show(_ next: WaveHistory, isAtRest nextIsAtRest: Bool = false, reduceMotion nextReduceMotion: Bool) {
        let restarts = nextReduceMotion != reduceMotion || next.isStopped != history.isStopped || history.isEmpty
        history = next
        isAtRest = nextIsAtRest
        reduceMotion = nextReduceMotion
        if restarts {
            restart()
        } else if isSliding, isShown {
            redraw(at: .now)
        }
    }

    override func layout() {
        super.layout()
        withoutActions {
            fade.frame = bounds
            fade.endPoint = CGPoint(x: bounds.width > 0 ? min(WaveSize.fade / bounds.width, 1) : 1, y: 0.5)
            line.frame = CGRect(x: 0, y: bounds.height / 2 - 0.5, width: bounds.width, height: 1)
            strip.frame = bounds
            for shape in [callQuiet, callLoud, voiceQuiet, voiceLoud] { shape.frame = bounds }
        }
        shownSlot = nil
        redraw(at: .now)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
        }
        restart()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    @objc private func occlusionChanged() {
        restart()
    }

    @objc private func tick() {
        redraw(at: .now)
        schedule(after: .now)
    }

    private func restart() {
        timer?.invalidate()
        timer = nil
        shownSlot = nil
        paint()
        guard isShown else {
            strip.removeAllAnimations()
            return
        }
        redraw(at: .now)
        if !history.isStopped, !history.isEmpty { schedule(after: .now) }
    }

    private func schedule(after now: Date) {
        let next: Date
        if isSliding, let position = history.position(at: now) {
            next = now.addingTimeInterval((1 - position.progress) * WaveHistory.period)
        } else {
            next = now.addingTimeInterval(WaveDrawing.reducedPeriod)
        }
        let timer = Timer(
            fireAt: next, interval: 0, target: self, selector: #selector(tick), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func redraw(at now: Date) {
        let marks = WaveDrawing.marks(of: history, in: bounds.size, at: now, isMoving: isMoving)
        withoutActions {
            callQuiet.path = path(of: marks) { $0.side == .call && $0.isQuiet }
            callLoud.path = path(of: marks) { $0.side == .call && !$0.isQuiet }
            voiceQuiet.path = path(of: marks) { $0.side == .voice && $0.isQuiet }
            voiceLoud.path = path(of: marks) { $0.side == .voice && !$0.isQuiet }
            voiceLoud.shadowPath = voiceLoud.path
        }
        let slot = history.position(at: now)?.slot
        guard slot != shownSlot || !isSliding else { return }
        shownSlot = slot
        slide(at: now)
    }

    private func slide(at now: Date) {
        strip.removeAnimation(forKey: "slide")
        let offset = WaveDrawing.offset(of: history, at: now, isMoving: isMoving)
        guard isSliding else {
            withoutActions { strip.setAffineTransform(CGAffineTransform(translationX: offset, y: 0)) }
            return
        }
        withoutActions { strip.setAffineTransform(.identity) }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = 0
        slide.toValue = -2 * WaveSize.step
        slide.duration = 2 * WaveHistory.period
        slide.beginTime =
            strip.convertTime(CACurrentMediaTime(), from: nil) + offset / WaveSize.step * WaveHistory.period
        slide.fillMode = .forwards
        slide.isRemovedOnCompletion = false
        strip.add(slide, forKey: "slide")
    }

    private func path(of marks: [WaveMark], where included: (WaveMark) -> Bool) -> CGPath {
        let path = CGMutablePath()
        for mark in marks where included(mark) {
            path.addRoundedRect(in: mark.rect, cornerWidth: WaveSize.bar / 2, cornerHeight: WaveSize.bar / 2)
        }
        return path
    }

    private func paint() {
        withoutActions {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let saffron = NSColor(resource: .saffron).cgColor
                let call = NSColor(resource: .waveCall).cgColor
                line.backgroundColor = NSColor(resource: .stageSeparator).cgColor
                voiceQuiet.fillColor = isAtRest ? call : saffron
                voiceLoud.fillColor = saffron
                voiceLoud.shadowColor = saffron
                callQuiet.fillColor = call
                callLoud.fillColor = call
            }
        }
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

private enum RehearsedCall {
    static let step: TimeInterval = 0.05

    static func noise(_ sample: Int, _ salt: Int) -> Double {
        var value = UInt64(truncatingIfNeeded: sample &* 2_654_435_761 &+ salt &* 40_503)
        value ^= value >> 13
        value &*= 0x5bd1_e995
        value ^= value >> 15
        return Double(value % 1_000) / 1_000
    }

    static func speaker(at sample: Int) -> WaveMark.Side? {
        switch (sample / 50) % 5 {
        case 0, 1: .call
        case 2, 3: .voice
        default: nil
        }
    }

    static func level(of side: WaveMark.Side, at sample: Int) -> Double {
        guard speaker(at: sample) == side else { return 0.01 }
        let drift = 0.45 + 0.5 * noise(sample / 6, side == .voice ? 1 : 2)
        return drift * (0.55 + 0.45 * noise(sample, 3))
    }

    static func history(
        from start: Date, to time: Date, stoppedAfter stop: TimeInterval? = nil,
        voice: (Int) -> Double? = { level(of: .voice, at: $0) },
        call: (Int) -> Double? = { level(of: .call, at: $0) }
    ) -> WaveHistory {
        var history = WaveHistory()
        let last = Int(min(stop ?? .infinity, time.timeIntervalSince(start)) / step)
        for sample in 0...max(last, 0) {
            history.record(
                voice: voice(sample), call: call(sample), at: start.addingTimeInterval(Double(sample) * step))
        }
        if let stop { history.stop(at: start.addingTimeInterval(stop)) }
        return history
    }
}

private struct RehearsedWave: View {
    let name: String
    var isInCall = true
    let history: (Date) -> WaveHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: name).textStyle(.small).foregroundStyle(Color(.onStage2))
            TimelineView(.periodic(from: .now, by: RehearsedCall.step)) { context in
                Wave(history: history(context.date), isInCall: isInCall)
            }
        }
    }
}

#Preview("Conversation") {
    let opened = Date.now
    let start = opened.addingTimeInterval(-40)
    ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            RehearsedWave(name: "Both, in turn") { RehearsedCall.history(from: start, to: $0) }
            RehearsedWave(name: "Silence") {
                RehearsedCall.history(from: start, to: $0, voice: { _ in 0 }, call: { _ in 0 })
            }
            RehearsedWave(name: "Microphone missing") {
                RehearsedCall.history(from: start, to: $0, voice: { _ in nil })
            }
            RehearsedWave(name: "Muted, then back") {
                RehearsedCall.history(from: start, to: $0) { sample in
                    (700..<900).contains(sample) ? nil : RehearsedCall.level(of: .voice, at: sample)
                }
            }
            RehearsedWave(name: "Call never heard", isInCall: false) {
                RehearsedCall.history(from: start, to: $0, call: { _ in 0 })
            }
            RehearsedWave(name: "Just started") { RehearsedCall.history(from: opened, to: $0) }
            RehearsedWave(name: "Stopped") { RehearsedCall.history(from: start, to: $0, stoppedAfter: 30) }
            RehearsedWave(name: "Out of range") {
                RehearsedCall.history(
                    from: start, to: $0, voice: { [3, -1, .nan, .infinity][$0 % 4] }, call: { _ in -.infinity })
            }
        }
        .padding(24)
    }
    .frame(width: 640, height: 900)
    .background(Color(.stage))
}
