import SwiftUI

struct TrackProgressBars: View {
    let tracks: [StatusCard.Track]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Spacing.space3, verticalSpacing: 6) {
            ForEach(tracks, id: \.name) { track in
                GridRow {
                    Text(track.name)
                        .textStyle(.small)
                        .foregroundStyle(Color(.text2))
                        .fixedSize()
                        .accessibilityHidden(true)
                    ProgressBars(label: track.name, bars: track.bars, share: track.share)
                }
            }
        }
    }
}

struct ProgressBars: View {
    var label = localized("Progress")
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
        .accessibilityLabel(label)
        .accessibilityValue(share.map(Wording.percent) ?? "")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

enum BarTrack {
    static let lightOpacity = 0.6
}

struct ShareBar: View {
    let share: Double
    let height: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Capsule()
            .fill(Color(.track).opacity(colorScheme == .light ? BarTrack.lightOpacity : 1))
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Capsule()
            .fill(Color(.track).opacity(colorScheme == .light ? BarTrack.lightOpacity : 1))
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
