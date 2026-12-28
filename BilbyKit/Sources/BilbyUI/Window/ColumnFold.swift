import CoreGraphics
import SwiftUI

enum ColumnWidth {
    static let list: ClosedRange<CGFloat> = 260...400
    static let listIdeal: CGFloat = 360
    static let detail: CGFloat = 420
    static let comfortableDetail: CGFloat = 440
}

enum ColumnFold {
    static let settling: TimeInterval = 0.6

    static func width(withList list: CGFloat) -> CGFloat {
        list + ColumnWidth.comfortableDetail + 1
    }

    static func widestList(in width: CGFloat) -> CGFloat {
        min(max(width - ColumnWidth.comfortableDetail - 1, ColumnWidth.list.lowerBound), ColumnWidth.list.upperBound)
    }

    static func neededWidth(for columns: NavigationSplitViewVisibility, list: CGFloat) -> CGFloat {
        columns == .detailOnly ? 0 : width(withList: list)
    }

    static func columns(
        _ preferred: NavigationSplitViewVisibility, from shown: NavigationSplitViewVisibility, list: CGFloat,
        fitting width: CGFloat
    ) -> NavigationSplitViewVisibility {
        let narrowest = shown == .detailOnly ? list : ColumnWidth.list.lowerBound
        return preferred != .detailOnly && width >= self.width(withList: narrowest) ? .all : .detailOnly
    }
}
