import Testing
import Foundation
@testable import ConnCore

/// The Watch column widths (README "Resizing a column"): `WatchWidths`.
@Suite("Watch column widths") struct WatchWidthsTests {
    private func close(_ a: [Double], _ b: [Double], _ tolerance: Double = 0.001) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    @Test func columnsAreEqualUntilABorderIsDragged() {
        let w = WatchWidths()
        for n in 1...4 { #expect(close(w.widths(count: n, available: 1200, minimum: 300 / 2), Array(repeating: 1200 / Double(n), count: n))) }
        #expect(!w.isCustom(count: 3))
    }

    @Test func aBorderMovesRoomBetweenItsTwoColumnsOnly() {
        let start = [400.0, 400, 400]
        let out = WatchWidths.dragged(start, border: 0, by: 100, minimum: 300)
        #expect(close(out, [500, 300, 400]))
        #expect(close(WatchWidths.dragged(start, border: 1, by: -80, minimum: 300), [400, 320, 480]))
        #expect(out.reduce(0, +) == start.reduce(0, +))
    }

    @Test func noColumnGoesUnderTheMinimumWhateverTheDrag() {
        let start = [400.0, 400, 400]
        #expect(close(WatchWidths.dragged(start, border: 0, by: 10_000, minimum: 300), [500, 300, 400]))
        #expect(close(WatchWidths.dragged(start, border: 0, by: -10_000, minimum: 300), [300, 500, 400]))
        // Two columns that have only the minimum between them have nothing to move.
        #expect(WatchWidths.dragged([300, 300, 600], border: 0, by: 50, minimum: 300) == [300, 300, 600])
        // A drag that is not a number moves nothing, and a border that is not there neither.
        #expect(WatchWidths.dragged(start, border: 0, by: .nan, minimum: 300) == start)
        #expect(WatchWidths.dragged(start, border: 2, by: 10, minimum: 300) == start)
    }

    @Test func theWidthsTheDragEndedWithAreKeptAsSharesOfTheRow() {
        var w = WatchWidths()
        w.set([500, 300, 400])
        #expect(w.isCustom(count: 3) && !w.isCustom(count: 2))
        #expect(close(w.widths(count: 3, available: 1200, minimum: 300), [500, 300, 400]))
        // A wider window keeps the proportions, a narrower one too.
        #expect(close(w.widths(count: 3, available: 2400, minimum: 300), [1000, 600, 800]))
        // 1050 points: the middle column would be 262.5, so it takes 300 and the other two give up the 37.5 in proportion to what they had.
        #expect(close(w.widths(count: 3, available: 1050, minimum: 300), [416.667, 300, 333.333], 0.01))
    }

    @Test func aNarrowWindowKeepsEveryColumnAtTheMinimumAndTheOthersGiveTheDifference() {
        var w = WatchWidths()
        w.set([100, 800, 100])     // a column dragged very small is shown at the minimum when the window is narrow enough
        let out = w.widths(count: 3, available: 1000, minimum: 300)
        #expect(out.allSatisfy { $0 >= 300 - 0.001 } && abs(out.reduce(0, +) - 1000) < 0.001)
        #expect(close(out, [300, 400, 300]))
        // No room for the minimum in every column: each is the minimum and the row scrolls.
        #expect(w.widths(count: 3, available: 800, minimum: 300) == [300, 300, 300])
        #expect(w.widths(count: 3, available: 900, minimum: 300) == [300, 300, 300])
    }

    @Test func eachCountKeepsItsOwnWidthsAndAResetGivesEqualColumnsForThatCountOnly() {
        var w = WatchWidths()
        w.set([700, 500])
        w.set([500, 300, 400])
        #expect(close(w.widths(count: 2, available: 1200, minimum: 300), [700, 500]))
        #expect(close(w.widths(count: 3, available: 1200, minimum: 300), [500, 300, 400]))
        #expect(close(w.widths(count: 4, available: 1200, minimum: 300 / 2), [300, 300, 300, 300]))
        w.reset(count: 3)
        #expect(close(w.widths(count: 3, available: 1200, minimum: 300), [400, 400, 400]))
        #expect(close(w.widths(count: 2, available: 1200, minimum: 300), [700, 500]))
    }

    @Test func theEvenWidthsButtonIsOnOnlyWhileTheColumnsAreNotAllTheSameWidth() {
        var w = WatchWidths()
        // Never resized: equal already, for every count, so nothing to put right.
        for n in 1...4 { #expect(!w.isUneven(count: n)) }
        w.set([500, 300, 400])
        #expect(w.isUneven(count: 3))
        #expect(!w.isUneven(count: 2) && !w.isUneven(count: 4))          // the other counts were never dragged
        // A border dragged back to where it began (a point off in a 1200 point row) is equal for this purpose: the shares are within a thousandth.
        w.set([400, 400.5, 399.5])
        #expect(!w.isUneven(count: 3) && w.isCustom(count: 3))
        w.set([410, 400, 390])
        #expect(w.isUneven(count: 3))
        // Putting the count back to equal turns the button off for it and leaves the others as they were.
        w.set([700, 500])
        w.reset(count: 3)
        #expect(!w.isUneven(count: 3) && !w.isCustom(count: 3) && w.isUneven(count: 2))
        // Read back from the settings it is the same answer, and a count that was dragged only to the minimum of one column is uneven.
        let back = WatchWidths.decode(w.encoded())
        #expect(back.isUneven(count: 2) && !back.isUneven(count: 3))
        var m = WatchWidths()
        m.set([300, 900, 300, 300])
        #expect(m.isUneven(count: 4))
    }

    @Test func aColumnOnItsOwnIsTwiceAsWideAsEachOfTheOthersAndTheyShareTheRest() {
        // Three columns: half the row and a quarter each, whichever column it is.
        for index in 0..<3 {
            var expect = [311.75, 311.75, 311.75]
            expect[index] = 623.5
            #expect(close(WatchWidths.alone(count: 3, index: index, available: 1247, minimum: 300), expect))
        }
        #expect(close(WatchWidths.alone(count: 3, index: 1, available: 1647, minimum: 300), [411.75, 823.5, 411.75]))
        // Two columns: two thirds and a third. Four: two fifths and a fifth each.
        #expect(close(WatchWidths.alone(count: 2, index: 0, available: 1647, minimum: 300), [1098, 549]))
        #expect(close(WatchWidths.alone(count: 2, index: 1, available: 1247, minimum: 300), [415.667, 831.333], 0.01))
        #expect(close(WatchWidths.alone(count: 4, index: 0, available: 2000, minimum: 300), [800, 400, 400, 400]))
        // Always the row, exactly, and twice an other column while none is held at the minimum.
        for (n, room) in [(2, 1247.0), (3, 1647.0), (4, 2500.0)] {
            let w = WatchWidths.alone(count: n, index: n - 1, available: room, minimum: 300)
            #expect(abs(w.reduce(0, +) - room) < 0.001 && abs(w[n - 1] - 2 * w[0]) < 0.001)
        }
    }

    @Test func aColumnOnItsOwnNeverLeavesTheOthersUnderTheMinimum() {
        // Four columns in 1247 points: a fifth would be 249, so the others take the minimum and the column on its own the rest.
        #expect(close(WatchWidths.alone(count: 4, index: 2, available: 1247, minimum: 300), [300, 300, 347, 300]))
        #expect(close(WatchWidths.alone(count: 3, index: 0, available: 1000, minimum: 300), [400, 300, 300]))
        // No room for the minimum in every column: each is the minimum and the row scrolls, as for the person's own widths.
        #expect(WatchWidths.alone(count: 3, index: 1, available: 900, minimum: 300) == [300, 300, 300])
        #expect(WatchWidths.alone(count: 3, index: 1, available: 500, minimum: 300) == [300, 300, 300])
        for room in stride(from: 901.0, through: 3000.0, by: 37) {
            let w = WatchWidths.alone(count: 3, index: 1, available: room, minimum: 300)
            #expect(w.allSatisfy { $0 >= 300 - 0.001 } && abs(w.reduce(0, +) - room) < 0.001 && w[1] >= w[0] - 0.001)
        }
    }

    @Test func aColumnOnItsOwnLeavesWhatThePersonChoseAlone() {
        var w = WatchWidths()
        w.set([500, 300, 400])
        let kept = w
        _ = WatchWidths.alone(count: 3, index: 1, available: 1200, minimum: 300)
        #expect(w == kept && close(w.widths(count: 3, available: 1200, minimum: 300), [500, 300, 400]))
        #expect(WatchWidths.decode(w.encoded()) == w)
    }

    @Test func oneColumnOrAnIndexThatIsNotThereGivesEqualColumns() {
        #expect(close(WatchWidths.alone(count: 1, index: 0, available: 1200, minimum: 300), [1200]))
        #expect(close(WatchWidths.alone(count: 3, index: 5, available: 1200, minimum: 300), [400, 400, 400]))
        #expect(WatchWidths.alone(count: 0, index: 0, available: 1200, minimum: 300).isEmpty)
    }

    @Test func oneColumnHasNoBorderAndNothingIsKeptForIt() {
        var w = WatchWidths()
        w.set([1200])
        #expect(!w.isCustom(count: 1))
        w.set([100, .nan])
        w.set([100, -5])
        #expect(!w.isCustom(count: 2))
    }

    @Test func widthsSurviveBeingWrittenToTheSettingsAndReadBack() {
        var w = WatchWidths()
        w.set([700, 500])
        w.set([500, 300, 400])
        let back = WatchWidths.decode(w.encoded())
        #expect(back.isCustom(count: 2) && back.isCustom(count: 3) && !back.isCustom(count: 4))
        #expect(close(back.widths(count: 2, available: 1200, minimum: 300), [700, 500]))
        #expect(close(back.widths(count: 3, available: 1200, minimum: 300), [500, 300, 400]))
    }

    @Test func aDamagedSettingGivesEqualColumnsNeverASurprise() {
        func decode(_ json: String) -> WatchWidths { WatchWidths.decode(Data(json.utf8)) }
        #expect(decode("not json") == WatchWidths())
        #expect(WatchWidths.decode(nil) == WatchWidths())
        #expect(decode(#"{"3":[0.5,0.5]}"#) == WatchWidths())                 // the wrong number of values for the count
        #expect(decode(#"{"2":[0.99,0.01]}"#) == WatchWidths())               // a column that would vanish
        #expect(decode(#"{"2":[0.2,0.2]}"#) == WatchWidths())                 // shares that do not add up
        #expect(decode(#"{"1":[1.0]}"#) == WatchWidths())                     // one column has no border
        #expect(decode(#"{"9":[0.5,0.5]}"#) == WatchWidths())
        #expect(decode(#"{"2":["a","b"]}"#) == WatchWidths())
        // A good entry beside a bad one survives.
        let mixed = decode(#"{"2":[0.4,0.6],"3":[0.5,0.5]}"#)
        #expect(mixed.isCustom(count: 2) && !mixed.isCustom(count: 3))
    }
}
