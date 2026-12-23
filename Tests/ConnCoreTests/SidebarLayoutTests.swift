// The SPACES list shows whole rows or none (a sliver of a sixth row was seen under "space 5" once the 4 pt grid made rows 2 points shorter): the arithmetic.
import Testing
import Foundation
import ConnCore

@Suite("Sidebar layout: whole rows") struct SidebarLayoutTests {
    private let pitch = SidebarLayout.spaceRowHeight + SidebarLayout.rowSpacing

    @Test func theRowHeightIsOnTheGridAndFiveRowsFitTheBudget() {
        #expect(Space.isOnGrid(SidebarLayout.spaceRowHeight))
        #expect(SidebarLayout.spacesList(count: 6).rows == 5 && SidebarLayout.spacesList(count: 6).height == 204)
        // The section stays inside its 236 points: header 25, list, 4 under it.
        for n in 0...40 { #expect(25 + SidebarLayout.spacesList(count: n).height + 4 <= 236 || SidebarLayout.spacesList(count: n).height == 0) }
    }

    @Test func oneToEightSpacesShowWholeRowsAndTheListIsExactlyThatTall() {
        for n in 1...8 {
            let f = SidebarLayout.spacesList(count: n)
            #expect(f.rows == min(n, 5), "\(n) spaces")
            #expect(f.height == Double(f.rows) * pitch - SidebarLayout.rowSpacing, "\(n) spaces: \(f.height)")
        }
    }

    @Test func noCountEverLeavesARowCutByTheListsBottomEdge() {
        // The next row (if any) starts at rows * pitch: below the list's bottom edge (rows * pitch - spacing), so none of it shows.
        for n in 0...60 {
            let f = SidebarLayout.spacesList(count: n)
            #expect(f.height == 0 || (f.height + SidebarLayout.rowSpacing).truncatingRemainder(dividingBy: pitch) == 0, "\(n) spaces: \(f.height)")
            if n > f.rows { #expect(Double(f.rows) * pitch > f.height) }
        }
    }

    @Test func noSpacesIsNoHeightAndATinyBudgetStillShowsOneRow() {
        #expect(SidebarLayout.spacesList(count: 0) == SidebarLayout.Fit(height: 0, rows: 0))
        let tiny = SidebarLayout.wholeRows(count: 4, rowHeight: 40, spacing: 1, budget: 10)
        #expect(tiny.rows == 1 && tiny.height == 40)
    }

    @Test func theRuleHoldsForOtherRowHeightsAndBudgets() {
        for (h, s, b) in [(39.0, 1.0, 211.0), (42.0, 1.0, 207.0), (40.0, 0.0, 200.0), (24.0, 2.0, 100.0)] {
            for n in 1...30 {
                let f = SidebarLayout.wholeRows(count: n, rowHeight: h, spacing: s, budget: b)
                #expect(f.rows >= 1 && f.rows <= n)
                #expect(f.height == Double(f.rows) * (h + s) - s)
                #expect(f.height <= b || f.rows == 1, "\(h) \(s) \(b) \(n): \(f)")
            }
        }
    }
}

@Suite("Sidebar layout: the grouped list (H3b)") struct GroupedSidebarLayoutTests {
    @Test func aHeaderCountsAsARowAndNoMoreThanFiveRowsShow() {
        // Two headers and two spaces are four rows of 40 with 1 between them: 163. Seven rows stop at five: 204.
        #expect(SidebarLayout.groupedSpacesList(groups: [(1, false), (1, false)]) == SidebarLayout.Fit(height: 163, rows: 4))
        #expect(SidebarLayout.groupedSpacesList(groups: [(3, false), (2, false)]) == SidebarLayout.Fit(height: 204, rows: 5))
    }

    @Test func aFoldedMachineIsOnlyItsHeader() {
        #expect(SidebarLayout.groupedSpacesList(groups: [(3, true), (2, true)]) == SidebarLayout.Fit(height: 81, rows: 2))
        #expect(SidebarLayout.groupedSpacesList(groups: [(6, true), (1, false)]) == SidebarLayout.Fit(height: 122, rows: 3))
    }

    @Test func noMachinesIsNoHeight() {
        #expect(SidebarLayout.groupedSpacesList(groups: []) == SidebarLayout.Fit(height: 0, rows: 0))
    }
}
