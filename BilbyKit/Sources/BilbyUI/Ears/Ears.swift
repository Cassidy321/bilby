import SwiftUI

public struct Ears: View {
    private let voice: Double?
    private let call: Double?
    private let size: EarsSize

    public init(voice: Double?, call: Double?, size: EarsSize) {
        self.voice = EarMotion.normalized(voice)
        self.call = EarMotion.normalized(call)
        self.size = size
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: size.gap) {
            Ear(level: voice, side: .voice, size: size)
            Ear(level: call, side: .call, size: size)
        }
        .frame(height: size.maxHeight, alignment: .bottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Levels", bundle: .module))
        .accessibilityValue(
            Text("your voice: \(EarLevel(voice).name), the call: \(EarLevel(call).name)", bundle: .module)
        )
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct Ear: View {
    let level: Double?
    let side: EarSide
    let size: EarsSize
    @State private var shown: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(level: Double?, side: EarSide, size: EarsSize) {
        self.level = level
        self.side = side
        self.size = size
        _shown = State(initialValue: level)
    }

    var body: some View {
        Capsule(style: .circular)
            .fill(shown == nil ? size.flatColor : Color(.saffron))
            .frame(width: size.width, height: EarMotion.height(level: shown, size: size))
            .rotationEffect(EarMotion.tilt(level: shown, side: side), anchor: .bottom)
            .onChange(of: level) { old, new in
                let animation = EarMotion.animation(
                    from: EarMotion.height(level: old, size: size),
                    to: EarMotion.height(level: new, size: size),
                    reduceMotion: reduceMotion
                )
                withAnimation(animation) {
                    shown = new
                }
            }
    }
}

#Preview("States") {
    Grid(alignment: .bottom, horizontalSpacing: 56, verticalSpacing: 32) {
        ForEach([EarsSize.recording, .compact, .inline], id: \.self) { size in
            GridRow {
                Ears(voice: 0.8, call: 0.4, size: size)
                Ears(voice: 0, call: 0, size: size)
                Ears(voice: 0.5, call: nil, size: size)
            }
        }
    }
    .padding(40)
}

#Preview("Moving") {
    TimelineView(.periodic(from: .now, by: 0.1)) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        Ears(voice: max(0, sin(t * 2.1)), call: max(0, sin(t * 1.3 + 1)), size: .recording)
            .padding(40)
    }
}
