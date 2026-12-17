import SwiftUI

public struct Ears: View {
    private let voice: Double?
    private let call: Double?
    private let size: EarsSize
    private let isInCall: Bool
    private let isVoiceMuted: Bool

    public init(
        voice: Double?, call: Double?, size: EarsSize, isInCall: Bool = true, isVoiceMuted: Bool = false
    ) {
        self.voice = EarMotion.normalized(voice)
        self.call = EarMotion.normalized(call)
        self.size = size
        self.isInCall = isInCall
        self.isVoiceMuted = isVoiceMuted
    }

    private var voiceName: String {
        isVoiceMuted ? localized("muted") : EarLevel(voice).name
    }

    public var body: some View {
        HStack(spacing: size.gap) {
            Ear(level: voice, side: .voice, size: size)
                .frame(width: size.width, height: size.maxHeight)
            Ear(level: call, side: .call, size: size)
                .frame(width: size.width, height: size.maxHeight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Levels", bundle: .module))
        .accessibilityValue(
            isInCall
                ? Text("your voice: \(voiceName), the call: \(EarLevel(call).name)", bundle: .module)
                : Text("your voice: \(voiceName), Mac audio: \(EarLevel(call).name)", bundle: .module)
        )
        .accessibilityAddTraits(.updatesFrequently)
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
