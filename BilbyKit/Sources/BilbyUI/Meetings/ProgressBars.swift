import SwiftUI

struct ProgressBars: View {
    let bars: [StatusCard.Bar]
    let share: Double?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                switch bar {
                case .share(let share): ShareBar(share: share, height: BarHeight.card)
                case .running: RunningBar()
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Progress", bundle: .module))
        .accessibilityValue(share.map(Wording.percent) ?? "")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct ShareBar: View {
    let share: Double
    let height: CGFloat

    var body: some View {
        Capsule()
            .fill(Color(.track))
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { area in
                    Filling()
                        .frame(width: area.size.width * min(max(share, 0), 1))
                }
            }
            .clipShape(.capsule)
    }
}

private struct RunningBar: View {
    private static let period = 1.5
    private static let width = 0.28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(Color(.track))
            .frame(height: BarHeight.card)
            .overlay(alignment: .leading) {
                if reduceMotion {
                    Filling()
                        .opacity(0.55)
                } else {
                    GeometryReader { area in
                        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                            Filling()
                                .frame(width: area.size.width * Self.width)
                                .offset(x: area.size.width * (1 - Self.width) * Self.travel(at: context.date))
                        }
                    }
                }
            }
            .clipShape(.capsule)
    }

    private static func travel(at date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate / period
        return (1 - cos(phase * .pi)) / 2
    }
}

private struct Filling: View {
    var body: some View {
        Capsule()
            .fill(Color(.saffron))
            .overlay {
                Capsule()
                    .strokeBorder(Color(.accentBorder))
            }
    }
}
