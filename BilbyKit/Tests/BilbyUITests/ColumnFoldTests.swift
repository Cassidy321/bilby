import SwiftUI
import Testing

@testable import BilbyUI

struct ColumnFoldTests {
    @Test func theListAndTheMeetingStaySideBySideUntilTheWindowIsTooNarrow() {
        #expect(ColumnFold.columns(.all, from: .all, list: 360, fitting: 1180) == .all)
        #expect(ColumnFold.columns(.all, from: .all, list: 360, fitting: 701) == .all)
        #expect(ColumnFold.columns(.all, from: .all, list: 360, fitting: 700) == .detailOnly)
        #expect(ColumnFold.columns(.all, from: .all, list: 360, fitting: 420) == .detailOnly)
    }

    @Test func aFoldedListComesBackOnceItsWholeWidthFits() {
        #expect(ColumnFold.columns(.all, from: .detailOnly, list: 360, fitting: 800) == .detailOnly)
        #expect(ColumnFold.columns(.all, from: .detailOnly, list: 360, fitting: 801) == .all)
        #expect(ColumnFold.columns(.all, from: .detailOnly, list: 260, fitting: 701) == .all)
    }

    @Test func aListTheUserHidStaysHiddenWhenThereIsRoomAgain() {
        #expect(ColumnFold.columns(.detailOnly, from: .detailOnly, list: 360, fitting: 1400) == .detailOnly)
    }

    @Test func showingTheListAsksForRoomForBothColumns() {
        let needed = ColumnFold.width(withList: 360)
        #expect(ColumnFold.columns(.all, from: .detailOnly, list: 360, fitting: needed) == .all)
        #expect(ColumnFold.columns(.all, from: .detailOnly, list: 360, fitting: needed - 1) == .detailOnly)
    }

    @Test func theListGivesItsWidthToTheMeetingBeforeFolding() {
        #expect(ColumnFold.widestList(in: 1900) == ColumnWidth.list.upperBound)
        #expect(ColumnFold.widestList(in: 761) == 320)
        #expect(ColumnFold.widestList(in: 701) == ColumnWidth.list.lowerBound)
        #expect(ColumnFold.widestList(in: 420) == ColumnWidth.list.lowerBound)
    }

    @Test @MainActor func theListTakesItsWidthBackWhenTheWindowGrowsAgain() {
        let list = ListWidth()
        list.windowChanged(to: 1180)
        #expect(list.limits == 260...400)

        list.windowChanged(to: 741)
        list.listChanged(to: 300)
        #expect(list.limits == 300...300)
        list.letGo()
        #expect(list.limits == 260...300)

        list.windowChanged(to: 1180)
        #expect(list.limits == 360...400)
        list.letGo()
        #expect(list.limits == 260...400)
    }

    @Test @MainActor func theWidthTheUserGaveTheListIsKept() {
        let list = ListWidth()
        list.windowChanged(to: 1180)
        list.listChanged(to: 290)

        list.windowChanged(to: 1400)
        #expect(list.limits == 290...400)
        list.letGo()
    }

    @Test @MainActor func theWidthsOfAnOpeningListAreNotTheUsers() {
        let list = ListWidth()
        list.windowChanged(to: 1180)
        list.listChanged(to: 380)

        list.hold()
        list.listChanged(to: 390)
        #expect(list.preferred == 380)
        #expect(list.limits == 380...400)
        list.letGo()
    }

    @Test func theListFoldsBeforeTheColumnsReachTheirNarrowest() {
        let narrowest = ColumnWidth.list.lowerBound + ColumnWidth.detail + 1
        #expect(ColumnFold.columns(.all, from: .all, list: 360, fitting: narrowest) == .detailOnly)
    }
}
