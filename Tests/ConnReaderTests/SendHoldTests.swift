import Testing
import Foundation
@testable import ConnReader

@MainActor @Suite("Message bar: the Undo window") struct SendHoldTests {
    @MainActor final class Owner {}

    /// Writes down what the hold tells its bars.
    @MainActor final class Seen: SendHoldObserver {
        var events: [String] = []
        func sendHold(_ hold: SendHold, did event: SendHoldEvent) {
            switch event {
            case .changed: events.append("changed")
            case .departed(let s): events.append("departed \(s.typed)")
            case .undone(let s, _): events.append("undone \(s.typed)")
            case .ended(let s, _): events.append("ended \(s.typed)")
            }
        }
    }

    func held(_ text: String = "hello", sid: String = "s1") -> HeldMessage { HeldMessage(sid: sid, message: OutgoingMessage(text: text), at: 1) }

    @Test func theWindowIsFiveSeconds() { #expect(SendHold.defaultSeconds == 5) }

    @Test func aHeldMessageIsSentOnceWhenTheWindowEndsAndNotBefore() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        var ran = 0
        #expect(hold.begin(held()) { ran += 1 })
        clock.advance(4.9)
        #expect(ran == 0 && hold.send(in: ["s1"])?.flying == false)
        clock.advance(0.2)
        #expect(ran == 1 && hold.send(in: ["s1"])?.flying == true)
        clock.advance(60)
        #expect(ran == 1 && clock.pending == 0)
    }

    @Test func undoInsideTheWindowMeansTheSendNeverRuns() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        var ran = 0
        _ = hold.begin(held()) { ran += 1 }
        clock.advance(2)
        #expect(hold.undo(in: ["s1"]) && hold.send(in: ["s1"]) == nil)
        #expect(clock.pending == 0)
        clock.advance(60)
        #expect(ran == 0)
    }

    @Test func undoAfterTheWindowIsTooLateAndChangesNothing() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        var ran = 0
        _ = hold.begin(held()) { ran += 1 }
        clock.advance(5)
        #expect(!hold.undo(in: ["s1"]) && ran == 1 && hold.send(in: ["s1"]) != nil)
    }

    @Test func sendNowRunsTheSendAtOnceOnceAndUndoCannotFollow() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        var ran = 0
        _ = hold.begin(held()) { ran += 1 }
        #expect(hold.release(in: ["s1"]) && ran == 1)
        #expect(!hold.release(in: ["s1"]) && !hold.undo(in: ["s1"]))
        clock.advance(60)
        #expect(ran == 1)
    }

    @Test func aConversationHasOneMessageOnItsWayUntilItsRequestEnds() {
        let clock = ManualClock(), hold = SendHold(clock: clock), owner = Owner()
        var ran: [String] = []
        #expect(hold.begin(held("a"), owner: owner) { ran.append("a") })
        #expect(!hold.begin(held("b")) { ran.append("b") })
        clock.advance(5)
        #expect(!hold.begin(held("c")) { ran.append("c") }, "the request is still on its way")
        hold.finish(by: owner, .failed("no"))
        #expect(hold.begin(held("d")) { ran.append("d") })
        hold.undo(in: ["s1"])
        #expect(hold.begin(held("e")) { ran.append("e") })
        clock.advance(5)
        #expect(ran == ["a", "e"])
    }

    @Test func anotherConversationHasItsOwnWindow() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        var ran: [String] = []
        #expect(hold.begin(held("a")) { ran.append("a") })
        clock.advance(2)
        #expect(hold.begin(held("b", sid: "s2")) { ran.append("b") })
        #expect(hold.secondsLeft(in: ["s1"]) == 3 && hold.secondsLeft(in: ["s2"]) == 5)
        hold.undo(in: ["s2"])
        clock.advance(60)
        #expect(ran == ["a"])
    }

    @Test func theWindowCountsDownInWholeSecondsNeverReadingZeroWhileHeld() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        #expect(hold.secondsLeft(in: ["s1"]) == 0)
        _ = hold.begin(held("keep me")) {}
        #expect(hold.secondsLeft(in: ["s1"]) == 5)
        clock.advance(1.2); #expect(hold.secondsLeft(in: ["s1"]) == 4)
        clock.advance(3.0); #expect(hold.secondsLeft(in: ["s1"]) == 1)
        clock.advance(0.05); #expect(hold.secondsLeft(in: ["s1"]) == 1)
        let s = hold.send(in: ["s1"])
        #expect(s?.meta.message.text == "keep me" && s?.meta.sid == "s1")
    }

    @Test func aMessageIsFoundUnderEveryIdOfItsConversation() {
        let clock = ManualClock(), hold = SendHold(clock: clock)
        _ = hold.begin(held(), ids: ["old"]) {}
        #expect(hold.send(in: ["old"]) != nil && hold.send(in: ["new"]) == nil)
        hold.adopt(["old", "new"])
        #expect(hold.send(in: ["new"]) != nil)
        #expect(!hold.begin(held(sid: "new")) {})
        #expect(hold.send(in: []) == nil)
    }

    @Test func aSendFollowedElsewhereIsDroppedOnceItHasLeftAndNotBefore() {
        let clock = ManualClock(), hold = SendHold(clock: clock), owner = Owner()
        _ = hold.begin(held(), owner: owner) {}
        hold.drop(by: owner)
        #expect(hold.send(in: ["s1"]) != nil, "in its window it stays")
        clock.advance(5)
        hold.drop(by: owner)
        #expect(hold.send(in: ["s1"]) == nil)
        let next = hold.begin(held(), owner: owner) {}
        #expect(next)
    }

    @Test func aWindowWhoseBarIsGoneSendsNothing() {
        let clock = ManualClock(), hold = SendHold(clock: clock), seen = Seen()
        hold.add(seen)
        var ran = 0
        var owner: Owner? = Owner()
        _ = hold.begin(held(), owner: owner, typed: "hello") { ran += 1 }
        owner = nil
        clock.advance(5)
        #expect(ran == 0 && hold.send(in: ["s1"]) == nil && seen.events.last == "undone hello" && clock.pending == 0)
    }

    @Test func theBarsHearTheWindowTheDepartureAndTheEnd() {
        let clock = ManualClock(), hold = SendHold(clock: clock), seen = Seen(), owner = Owner()
        hold.add(seen)
        _ = hold.begin(held(), owner: owner, typed: "hello") {}
        clock.advance(1)
        #expect(seen.events == ["changed", "changed"])
        hold.release(in: ["s1"])
        hold.departed(by: owner)
        hold.note("Uploading the photo", by: owner)
        #expect(hold.send(by: owner)?.note == "Uploading the photo")
        hold.finish(by: owner, .failed("no"))
        #expect(seen.events == ["changed", "changed", "changed", "departed hello", "changed", "ended hello"])
        #expect(hold.send(by: owner) == nil && clock.pending == 0)
    }
}
