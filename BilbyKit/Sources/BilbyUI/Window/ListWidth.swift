import CoreGraphics
import Observation

@MainActor
@Observable
final class ListWidth {
    private(set) var limits = ColumnWidth.list
    @ObservationIgnored private(set) var preferred = ColumnWidth.listIdeal
    @ObservationIgnored private var widest = ColumnWidth.list.upperBound
    @ObservationIgnored private var isPlaced = false
    @ObservationIgnored private var holding: Task<Void, Never>?

    func windowChanged(to width: CGFloat) {
        widest = ColumnFold.widestList(in: width)
        guard isPlaced else {
            isPlaced = true
            return limit(from: ColumnWidth.list.lowerBound)
        }
        hold()
    }

    func hold() {
        limit(from: min(preferred, widest))
        holding?.cancel()
        holding = Task {
            try? await Task.sleep(for: .seconds(ColumnFold.settling))
            if !Task.isCancelled { letGo() }
        }
    }

    func listChanged(to width: CGFloat) {
        guard holding == nil, limits.contains(width) else { return }
        preferred = width
    }

    func letGo() {
        holding?.cancel()
        holding = nil
        limit(from: ColumnWidth.list.lowerBound)
    }

    private func limit(from narrowest: CGFloat) {
        let new = narrowest...widest
        if new != limits { limits = new }
    }
}
