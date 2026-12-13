import SwiftUI
import Testing

@testable import BilbyUI

struct ColumnFoldTests {
    @Test func theSidebarFoldsWhenTheWindowGetsNarrowLikeMail() {
        #expect(ColumnFold.columns(.all, fitting: 1180) == .all)
        #expect(ColumnFold.columns(.all, fitting: 1012) == .all)
        #expect(ColumnFold.columns(.all, fitting: 1000) == .doubleColumn)
        #expect(ColumnFold.columns(.all, fitting: 701) == .doubleColumn)
    }

    @Test func aSidebarTheUserHidStaysHiddenWhenThereIsRoomAgain() {
        #expect(ColumnFold.columns(.doubleColumn, fitting: 1400) == .doubleColumn)
    }

    @Test func theReaderKeepsItsComfortableWidthUntilTheSidebarFolds() {
        let reader = ColumnFold.neededWidth(for: .all) - ColumnWidth.sidebar.lowerBound - ColumnWidth.list.lowerBound
        #expect(reader >= ColumnWidth.comfortableDetail)
        #expect(ColumnWidth.detail < ColumnWidth.comfortableDetail)
    }
}
