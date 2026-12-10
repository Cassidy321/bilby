import SwiftUI

public struct Ears: View {
    private let voice: Double
    private let call: Double
    private let size: EarsSize

    public init(voice: Double, call: Double, size: EarsSize) {
        self.voice = voice
        self.call = call
        self.size = size
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: size.gap) {
            Ear(level: voice, size: size)
            Ear(level: call, size: size)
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
    let level: Double
    let size: EarsSize
    @State private var shown: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(level: Double, size: EarsSize) {
        self.level = level
        self.size = size
        _shown = State(initialValue: level)
    }

    var body: some View {
        Capsule()
            .fill(shown > 0 ? Color(.saffron) : size.flatColor)
            .frame(width: size.width, height: EarMotion.height(level: shown, size: size))
            .onChange(of: level) { old, new in
                withAnimation(EarMotion.animation(from: old, to: new, reduceMotion: reduceMotion)) {
                    shown = new
                }
            }
    }
}

#Preview("Sizes") {
    HStack(alignment: .bottom, spacing: 40) {
        Ears(voice: 0.7, call: 0.4, size: .recording)
        Ears(voice: 0.7, call: 0, size: .compact)
        Ears(voice: 0, call: 0.5, size: .inline)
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
