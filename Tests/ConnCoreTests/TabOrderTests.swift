import Testing
@testable import ConnCore

@Suite("Editor tab order") struct TabOrderTests {
    /// Tabs a b c d e f g in that order, with `pins` pinned.
    private func order(_ pins: Set<String> = []) -> TabOrder<String> {
        TabOrder(ids: ["a", "b", "c", "d", "e", "f", "g"], pinned: pins)
    }

    // MARK: pinned tabs come first

    @Test func pinnedTabsAreBroughtToTheFrontInTheirOwnOrder() {
        let o = order(["d", "b"])
        #expect(o.ids == ["b", "d", "a", "c", "e", "f", "g"])
        #expect(o.pinned == ["b", "d"])
    }

    @Test func aPinForATabThatIsNotThereIsDroppedAndRepeatedIdsCountOnce() {
        let o = TabOrder(ids: ["a", "b", "a", "c"], pinned: ["x", "c"])
        #expect(o.ids == ["c", "a", "b"])
        #expect(o.pinned == ["c"])
    }

    @Test func pinningMovesTheTabToTheEndOfThePinnedBlock() {
        var o = order(["a", "b"])
        o.pin("e")
        #expect(o.ids == ["a", "b", "e", "c", "d", "f", "g"])
        #expect(o.pinned == ["a", "b", "e"])
        o.pin("e")                  // pinned already: nothing moves
        o.pin("nope")
        #expect(o.ids == ["a", "b", "e", "c", "d", "f", "g"])
    }

    @Test func unpinningMovesTheTabToTheFrontOfTheOthers() {
        var o = order(["a", "b", "c"])
        o.unpin("a")
        #expect(o.ids == ["b", "c", "a", "d", "e", "f", "g"])
        #expect(o.pinned == ["b", "c"])
        o.unpin("a")                // not pinned: nothing moves
        #expect(o.ids == ["b", "c", "a", "d", "e", "f", "g"])
    }

    @Test func pinningThenUnpinningTheOnlyPinnedTabPutsItBackAtTheFrontOfTheOthers() {
        var o = order()
        o.pin("d")
        #expect(o.ids.first == "d")
        o.unpin("d")
        #expect(o.ids == ["d", "a", "b", "c", "e", "f", "g"])
        #expect(!o.hasPinned)
    }

    // MARK: close

    @Test func closeAllClosesEveryUnpinnedTabAndKeepsThePinnedOnes() {
        let o = order(["b", "e"])
        #expect(o.closing(.all, around: "g") == ["a", "c", "d", "f", "g"])
        #expect(o.closing(.all, around: "b") == ["a", "c", "d", "f", "g"])
    }

    @Test func closeToTheLeftClosesTheUnpinnedTabsLeftOfTheOneActedOn() {
        let o = order(["a"])        // a pinned, then b c d e f g
        #expect(o.closing(.toTheLeft, around: "e") == ["b", "c", "d"])
        #expect(o.closing(.toTheLeft, around: "b") == [])
        #expect(o.closing(.toTheLeft, around: "a") == [])
    }

    @Test func closeToTheRightClosesTheUnpinnedTabsRightOfTheOneActedOn() {
        let o = order(["a", "b"])
        #expect(o.closing(.toTheRight, around: "d") == ["e", "f", "g"])
        #expect(o.closing(.toTheRight, around: "g") == [])
    }

    @Test func actingOnAPinnedTabToTheRightStillSparesTheOtherPinnedTabs() {
        let o = order(["a", "b", "c"])
        #expect(o.closing(.toTheRight, around: "a") == ["d", "e", "f", "g"])
        #expect(o.closing(.toTheLeft, around: "c") == [])
    }

    @Test func nothingIsClosedWhenEverythingOnThatSideIsPinnedOrTheTabIsUnknown() {
        let o = TabOrder(ids: ["a", "b"], pinned: ["a", "b"])
        #expect(o.closing(.all, around: "a") == [])
        #expect(order().closing(.all, around: "zz") == [])
    }

    @Test func removingTabsTakesTheirPinsWithThem() {
        var o = order(["a", "b"])
        o.remove(["b", "d"])
        #expect(o.ids == ["a", "c", "e", "f", "g"])
        #expect(o.pinned == ["a"])
    }

    // MARK: move

    @Test func aTabMovesOnePlaceAtATime() {
        var o = order()
        let first = o.move("c", .left)
        #expect(first)
        #expect(o.ids == ["a", "c", "b", "d", "e", "f", "g"])
        let second = o.move("c", .right)
        let third = o.move("c", .right)
        #expect(second && third)
        #expect(o.ids == ["a", "b", "d", "c", "e", "f", "g"])
    }

    @Test func theFirstAndLastTabsCannotMovePastTheEnds() {
        var o = order()
        #expect(!o.canMove("a", .left))
        let movedLeft = o.move("a", .left)
        #expect(!movedLeft)
        #expect(!o.canMove("g", .right))
        #expect(o.canMove("a", .right) && o.canMove("g", .left))
        #expect(o.ids == ["a", "b", "c", "d", "e", "f", "g"])
    }

    @Test func aPinnedTabNeverPassesAnUnpinnedOneNorTheOtherWayRound() {
        var o = order(["a", "b"])
        #expect(o.canMove("a", .right) && !o.canMove("a", .left))
        #expect(!o.canMove("b", .right))            // the next one, c, is not pinned
        #expect(!o.canMove("c", .left))             // the one before it, b, is pinned
        let pinnedRight = o.move("b", .right)
        let unpinnedLeft = o.move("c", .left)
        #expect(!pinnedRight && !unpinnedLeft)
        #expect(o.ids == ["a", "b", "c", "d", "e", "f", "g"])
        let swapped = o.move("a", .right)
        #expect(swapped)
        #expect(o.ids == ["b", "a", "c", "d", "e", "f", "g"])
        let moved = o.move("d", .right)
        #expect(moved)
        #expect(o.ids == ["b", "a", "c", "e", "d", "f", "g"])
    }

    @Test func aTabThatIsNotThereDoesNotMove() {
        var o = order()
        #expect(!o.canMove("zz", .left))
        let moved = o.move("zz", .right)
        #expect(!moved)
    }

    // MARK: what is selected after a close

    @Test func theSelectedTabStaysSelectedWhenItIsNotClosed() {
        let o = order(["a"])
        let closed = o.closing(.toTheRight, around: "c")
        #expect(o.selection(afterClosing: closed, selected: "b", acted: "c") == "b")
        #expect(o.selection(afterClosing: closed, selected: "a", acted: "c") == "a")
    }

    @Test func whenTheSelectedTabIsClosedTheTabActedOnIsSelected() {
        let o = order()
        let right = o.closing(.toTheRight, around: "c")
        #expect(o.selection(afterClosing: right, selected: "f", acted: "c") == "c")
        let left = o.closing(.toTheLeft, around: "e")
        #expect(o.selection(afterClosing: left, selected: "a", acted: "e") == "e")
    }

    @Test func closeAllSelectsTheNearestTabThatStaysAndTheLeftOneOnATie() {
        let o = order(["a", "c"])           // a c pinned, then b d e f g
        let all = o.closing(.all, around: "e")
        #expect(all == ["b", "d", "e", "f", "g"])
        // selected d (place 3): c (place 1) is the nearest tab that stays
        #expect(o.selection(afterClosing: all, selected: "d", acted: "e") == "c")
        // selected a pinned tab stays
        #expect(o.selection(afterClosing: all, selected: "a", acted: "e") == "a")
    }

    @Test func closeAllWithNothingPinnedLeavesNothingSelected() {
        let o = order()
        #expect(o.selection(afterClosing: o.closing(.all, around: "c"), selected: "c", acted: "c") == nil)
    }

    @Test func aTieBetweenTwoTabsThatStayGoesToTheLeftOne() {
        let o = TabOrder(ids: ["p", "x", "q"], pinned: ["p"])
        // x closed, p stays on its left; q is not pinned and also closed: only p stays
        #expect(o.selection(afterClosing: ["x", "q"], selected: "x", acted: nil) == "p")
        // x selected and closed while p and q both stay: p (0) and q (2) are as near, the left one wins
        #expect(o.selection(afterClosing: ["x"], selected: "x", acted: nil) == "p")
    }
}
