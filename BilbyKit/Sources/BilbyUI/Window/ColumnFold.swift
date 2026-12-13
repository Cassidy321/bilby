import CoreGraphics
import SwiftUI

enum ColumnWidth {
    static let sidebar: ClosedRange<CGFloat> = 190...300
    static let sidebarIdeal: CGFloat = 220
    static let list: ClosedRange<CGFloat> = 260...400
    static let listIdeal: CGFloat = 300
    static let detail: CGFloat = 440
    static let comfortableDetail: CGFloat = 560
}

enum ColumnFold {
    static let settling: TimeInterval = 0.6
    static func neededWidth(for columns: NavigationSplitViewVisibility) -> CGFloat {
        guard columns == .all else { return 0 }
        return ColumnWidth.sidebar.lowerBound + ColumnWidth.list.lowerBound + ColumnWidth.comfortableDetail + 2
    }

    static func columns(_ preferred: NavigationSplitViewVisibility, fitting width: CGFloat)
        -> NavigationSplitViewVisibility
    {
        preferred == .all && width >= neededWidth(for: .all) ? .all : .doubleColumn
    }
}
