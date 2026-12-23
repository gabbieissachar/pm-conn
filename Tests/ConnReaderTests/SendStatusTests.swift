import Testing
import Foundation
@testable import ConnReader

@MainActor @Suite("Message bar: what it says about a message") struct SendStatusTests {
    let t: (Double) -> String = { BarPointer.time($0, timeZone: TimeZone(identifier: "UTC")!) }
    static let at: Double = 1_797_343_320   // 14:02 UTC

    func rec(agent: String? = "idle", delivered: String? = nil) -> SentRecord { SentRecord(at: Self.at, label: "Atlas", agent: agent, delivered: delivered) }

    @Test func inTheWindowItSaysNothingHasLeftAndOffersUndoAndNow() {
        let s = SendStatus.describe(rec(), hold: 4, now: Self.at, time: t)
        #expect(s.stage == .window && s.say == "Sending in 4 s \u{00B7} nothing has left this app yet" && s.actions == [.undo, .now])
    }

    @Test func onItsWayItHasLeftSoItIsTooLateToUndo() {
        let s = SendStatus.describe(rec(), flight: true, now: Self.at, time: t)
        #expect(s.stage == .flying && s.say == "Sending to Atlas now \u{00B7} too late to undo" && s.actions.isEmpty)
    }

    @Test func theLogSaysWhatBecameOfIt() {
        let ok = SendStatus.describe(rec(delivered: "delivered"), now: Self.at + 5, time: t)
        #expect(ok.stage == .delivered && ok.say == "Sent 14:02 \u{00B7} Atlas has it \u{00B7} too late to undo here" && ok.actions.isEmpty)
        let kept = SendStatus.describe(rec(delivered: "queued"), now: Self.at + 5, time: t)
        #expect(kept.stage == .heldByAgent && kept.say == "Sent 14:02 \u{00B7} Atlas was working and has it \u{00B7} too late to undo here" && kept.hint.contains("Press \u{2191} in the pane"))
        let answered = SendStatus.describe(rec(delivered: "answered_dialog"), now: Self.at + 5, time: t)
        #expect(answered.stage == .answered && answered.say.contains("went in as the answer to a question Atlas was asking") && answered.actions == [.dismiss])
        let late = SendStatus.describe(rec(delivered: "queued"), now: Self.at + 90, time: t)
        #expect(late.hint.isEmpty && late.actions == [.dismiss], "after a minute the hint goes and Dismiss stays")
    }

    @Test func withNoLogReadTheLineWaitsThenSaysTheLogDoesNotShowItYet() {
        let waiting = SendStatus.describe(rec(), now: Self.at + 5, time: t)
        #expect(waiting.stage == .delivered && waiting.say == "Sent 14:02 \u{00B7} waiting for Atlas \u{00B7} too late to undo here" && waiting.actions.isEmpty)
        let working = SendStatus.describe(rec(agent: "working"), now: Self.at + 5, time: t)
        #expect(working.stage == .heldByAgent && working.say == "Sent 14:02 \u{00B7} Atlas was working \u{00B7} too late to undo here" && !working.hint.isEmpty && working.actions.isEmpty)
        for agent in ["idle", "working"] {
            let later = SendStatus.describe(rec(agent: agent), now: Self.at + 61, time: t)
            #expect(later.stage == .stuck && later.say == "Sent 14:02 \u{00B7} not in the log yet; check the pane \u{00B7} too late to undo here" && later.hint.isEmpty && later.actions == [.dismiss], "\(agent)")
        }
    }

    @Test func undoIsOfferedOnlyInTheWindow() {
        for d in [nil, "delivered", "queued", "answered_dialog"] { #expect(!SendStatus.describe(rec(delivered: d), now: Self.at + 5, time: t).actions.contains(.undo)) }
        #expect(!SendStatus.describe(rec(), flight: true, now: Self.at, time: t).actions.contains(.undo))
    }

    // MARK: The question a command asks

    @Test func theFirstPressOpensTheQuestionAndTheSecondSends() {
        let clock = ManualClock(), ask = CommandAsk(clock: clock)
        #expect(ask.press(sid: "s", text: "/clear") == .ask && ask.open(sid: "s", text: "/clear") == "/clear")
        #expect(ask.press(sid: "s", text: "/clear") == .send && ask.open(sid: "s", text: "/clear") == "")
    }

    @Test func aSkillOrAnyOtherCommandIsNeverAskedAbout() {
        let clock = ManualClock(), ask = CommandAsk(clock: clock)
        for t in ["/bearings", "/bearings now", "hello", "/clearall"] { #expect(ask.press(sid: "s", text: t) == .send, "\(t)") }
    }

    @Test func theQuestionClosesWhenTheTextChangesAnotherConversationShowsKeepIsPressedOrItTimesOut() {
        let clock = ManualClock(), ask = CommandAsk(clock: clock)
        var closedByItself = 0
        ask.changed = { closedByItself += 1 }
        _ = ask.press(sid: "s", text: "/clear")
        ask.sync(sid: "s", text: "/clear now")
        #expect(ask.open(sid: "s", text: "/clear") == "", "other words")
        _ = ask.press(sid: "s", text: "/clear")
        ask.sync(sid: "t", text: "/clear")
        #expect(ask.open(sid: "s", text: "/clear") == "", "another conversation")
        _ = ask.press(sid: "s", text: "/clear")
        #expect(ask.close() && ask.open(sid: "s", text: "/clear") == "", "Keep")
        _ = ask.press(sid: "s", text: "/clear")
        clock.advance(5.9); #expect(ask.open(sid: "s", text: "/clear") == "/clear")
        clock.advance(0.2); #expect(ask.open(sid: "s", text: "/clear") == "" && closedByItself == 1)
        #expect(ask.press(sid: "s", text: "/clear") == .ask, "the same words later ask again")
    }
}
