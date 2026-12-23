import Testing
import Foundation
@testable import ConnReader

/// The header's three jumps (slice C2), the page's `jump` rule on made-up turns: which turns can be landed on, and which of them a press goes to from
/// where the window is.
@Suite("Native reader: the jump rules") struct JumpRulesTests {
    func turn(_ uid: String, _ source: String = "", ask: Bool = false, folded: Bool = false, settled: Bool = false) -> Turn {
        Turn(uid: uid, verdict: ask ? "needs-you" : "none", askState: settled ? "settled" : "", source: source, folded: folded)
    }
    let none: (String, String) -> Bool = { _, _ in false }

    // MARK: Which turns

    @Test func yoursAreTheTurnsTheBuilderSaysYouBeganThatAreNotHidden() {
        let turns = [turn("a", "captain"), turn("b", "firstmate"), turn("c", "captain"), turn("d", "wake"), turn("e", "captain"), turn("f", "peer")]
        #expect(JumpRules.candidates(.nextMine, in: turns, isHidden: none) == [0, 2, 4])
        #expect(JumpRules.candidates(.previousMine, in: turns, isHidden: none) == [0, 2, 4])
        // A hidden message is not landed on; a hidden reply of the same turn does not matter for yours.
        #expect(JumpRules.candidates(.nextMine, in: turns, isHidden: { $0 == "c" && $1 == "message" }) == [0, 4])
        #expect(JumpRules.candidates(.nextMine, in: turns, isHidden: { $0 == "c" && $1 == "reply" }) == [0, 2, 4])
    }

    @Test func asksAreTheRepliesThatStillWaitOnYouAndWereNotFoldedAsWakeUps() {
        let turns = [turn("a", "firstmate", ask: true), turn("b", "firstmate", ask: true, settled: true), turn("c", "wake", ask: true, folded: true),
                     turn("d", "firstmate"), turn("e", "peer", ask: true), turn("f", "captain", ask: true)]
        #expect(JumpRules.candidates(.nextAsk, in: turns, isHidden: none) == [0, 4, 5], "settled and folded asks are skipped; the source does not matter")
        #expect(JumpRules.candidates(.nextAsk, in: turns, isHidden: { $0 == "e" && $1 == "reply" }) == [0, 5], "a hidden reply is skipped")
        #expect(JumpRules.candidates(.nextAsk, in: turns, isHidden: { $0 == "e" && $1 == "message" }) == [0, 4, 5], "a hidden message is not a hidden reply")
    }

    @Test func aTurnIdThatAppearsTwiceIsOnePlaceTheLastOne() {
        let turns = [turn("a", "captain"), turn("b", "captain"), turn("a", "captain"), turn("c", "firstmate")]
        #expect(JumpRules.candidates(.nextMine, in: turns, isHidden: none) == [1, 2], "the scroll goes to the last turn with that id, so the first one is not a place")
        #expect(JumpRules.candidates(.nextMine, in: [], isHidden: none).isEmpty)
    }

    // MARK: Which of them

    /// Tops are in points from where a jump leaves a turn: 0 is "here", negative above it.
    func tops(_ t: [Int: Double]) -> (Int) -> Double { { t[$0] ?? .nan } }

    @Test func nextIsTheFirstOneMoreThanFourPointsBelowTheTop() {
        // The window is at turn 5 (the anchor); the candidates are turns 2, 5, 6, 9 and their tops are measured from the jump's resting place.
        let c = [2, 5, 6, 9]
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: true, top: tops([6: 40, 9: 300])) == 6)
        // The next one starts 3 points below the resting place: that is "here", so it is skipped and the one after is next.
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: true, top: tops([6: 3, 9: 300])) == 9)
        // 4 points is still here; 5 is not.
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: true, top: tops([6: 4, 9: 300])) == 9)
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: true, top: tops([6: 5, 9: 300])) == 6)
        #expect(JumpRules.target(candidates: c, anchor: 9, forward: true, top: tops([:])) == nil, "nothing after the last turn")
    }

    @Test func previousIsTheLastOneMoreThanFourPointsAboveTheTop() {
        let c = [2, 5, 6, 9]
        // At turn 7: turn 6 starts well above the top, so it is previous.
        #expect(JumpRules.target(candidates: c, anchor: 7, forward: false, top: tops([6: -200, 5: -900, 2: -3000])) == 6)
        // Turn 6 is the one a jump left at the top (0): previous is the one before it.
        #expect(JumpRules.target(candidates: c, anchor: 6, forward: false, top: tops([6: 0, 5: -250, 2: -3000])) == 5)
        // The turn right after the anchor may start a few points above the resting place (the window's first line is the anchor's): it counts as previous.
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: false, top: tops([6: -6, 5: -400, 2: -3000])) == 6)
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: false, top: tops([6: -3, 5: -400, 2: -3000])) == 5)
        #expect(JumpRules.target(candidates: c, anchor: 2, forward: false, top: tops([2: 0])) == nil, "nothing before the first one that is here")
        #expect(JumpRules.target(candidates: [], anchor: 3, forward: false, top: tops([:])) == nil)
    }

    @Test func aTurnTheLastJumpLeftALittleOffItsRestingPlaceIsNotLandedOnAgain() {
        let c = [2, 5, 6, 9]
        // The window is at turn 5 and the last jump went to 6, which the end of the text left 31 points low: by the rule alone 6 is next again.
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: true, top: tops([6: 31, 9: 300])) == 6)
        #expect(JumpRules.target(candidates: c, anchor: 5, held: 6, forward: true, top: tops([6: 31, 9: 300])) == 9)
        // Backward: the last jump went to 5, which was left 30 points high (so it is still "above" by the rule).
        #expect(JumpRules.target(candidates: c, anchor: 5, forward: false, top: tops([6: 20, 5: -30, 2: -1000])) == 5)
        #expect(JumpRules.target(candidates: c, anchor: 5, held: 5, forward: false, top: tops([6: 20, 5: -30, 2: -1000])) == 2)
        // A held turn beyond the end of the candidates changes nothing else.
        #expect(JumpRules.target(candidates: c, anchor: 9, held: 9, forward: true, top: tops([:])) == nil)
    }

    @Test func aPreviousInTheMiddleOfAnAnchorsOwnLongMessageGoesToItsStart() {
        // The window is inside turn 4, which is yours and starts 500 points above: previous is turn 4 itself.
        #expect(JumpRules.target(candidates: [1, 4, 8], anchor: 4, forward: false, top: tops([4: -500, 1: -4000, 5: 900])) == 4)
    }

    @Test func onlyTheFewTurnsLookedAtAreMeasured() {
        var asked: [Int] = []
        let c = Array(0..<3000).filter { $0 % 2 == 0 }
        _ = JumpRules.target(candidates: c, anchor: 1500, forward: true, top: { asked.append($0); return 100 })
        #expect(asked == [1502], "the first turn after the anchor was enough")
        asked = []
        _ = JumpRules.target(candidates: c, anchor: 1500, forward: false, top: { asked.append($0); return -100 })
        #expect(asked == [1500])
    }

    // MARK: Words and keys

    @Test func nothingToGoToSaysWhichJumpItWas() {
        #expect(JumpRules.nothing(.previousMine) == "Nothing earlier from you")
        #expect(JumpRules.nothing(.nextMine) == "Nothing later from you")
        #expect(JumpRules.nothing(.nextAsk) == "No later ask")
        #expect(!ReaderJump.previousMine.forward && ReaderJump.nextMine.forward && ReaderJump.nextAsk.forward)
    }

    @Test func theBareKeysAreTheJumpsAndNoOtherKeyIs() {
        #expect(JumpRules.jump(forKey: "j") == .nextMine)
        #expect(JumpRules.jump(forKey: "k") == .previousMine)
        #expect(JumpRules.jump(forKey: "n") == .nextAsk)
        for other in ["J", "K", "N", "W", "w", "q", "/", " ", "", "jj"] { #expect(JumpRules.jump(forKey: other) == nil, "\(other)") }
    }
}
