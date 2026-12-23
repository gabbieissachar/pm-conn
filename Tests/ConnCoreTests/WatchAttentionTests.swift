import Testing
import Foundation
import ConnCore

@Suite("Watch focus: hidden columns and the cue a finished turn leaves") struct WatchAttentionTests {
    let a = "aaaaaaaa-0000-4000-8000-000000000001"
    let b = "bbbbbbbb-0000-4000-8000-000000000002"
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func aSessionIsHiddenUntilItIsShownAndNothingHappensToItMeanwhileWhenItNeverWorked() {
        var w = WatchAttention()
        #expect(!w.isHidden(a) && w.isEmpty)
        w.hide(a, state: .idle)
        #expect(w.isHidden(a) && !w.isHidden(b))
        let r1 = w.observe(a, state: .idle, now: at(1))
        #expect(!r1)
        let r2 = w.advance(now: at(60))
        #expect(r2.isEmpty && w.cue(for: a) == nil)
        let r3 = w.show(a)
        #expect(r3 == nil)
        #expect(!w.isHidden(a))
    }

    @Test func aTurnThatEndsWhileHiddenRaisesACueOnceTheSessionHasStayedStopped() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        let r4 = w.observe(a, state: .working, now: at(0))
        #expect(!r4)
        let stopped = w.observe(a, state: .idle, now: at(10))             // stopped, not yet settled
        #expect(!stopped)
        #expect(w.cue(for: a) == nil && w.nextSettle == at(10 + WatchAttention.settle))
        let r5 = w.observe(a, state: .idle, now: at(11))
        #expect(!r5)
        let r6 = w.advance(now: at(10 + WatchAttention.settle))
        #expect(r6 == [a])
        #expect(w.cue(for: a) == .finished && w.cueTime(for: a) == at(10 + WatchAttention.settle))
        #expect(w.nextSettle == nil)
    }

    @Test func aSessionAlreadyWorkingWhenHiddenOwesACueForThatTurn() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .done, now: at(0))
        let r7 = w.advance(now: at(WatchAttention.settle))
        #expect(r7 == [a])
        #expect(w.cue(for: a) == .finished)
    }

    @Test func aPauseBetweenToolCallsIsNotATurnEnding() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .idle, now: at(0))
        let r8 = w.advance(now: at(1))
        #expect(r8.isEmpty)
        _ = w.observe(a, state: .working, now: at(2))                 // it carried on
        #expect(w.nextSettle == nil)
        let r9 = w.advance(now: at(30))
        #expect(r9.isEmpty && w.cue(for: a) == nil)
        _ = w.observe(a, state: .idle, now: at(40))
        let r10 = w.advance(now: at(40 + WatchAttention.settle))
        #expect(r10 == [a])
    }

    @Test func aTurnThatEndsOnAQuestionSaysTheSessionNeedsThePerson() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .blocked, now: at(0))
        let r11 = w.observe(a, state: .blocked, now: at(WatchAttention.settle))
        #expect(r11)
        #expect(w.cue(for: a) == .needsYou)
    }

    @Test func aStateWithNoSignalOrAnUnknownOneChangesNothing() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        let r12 = w.observe(a, state: nil, now: at(0))
        #expect(!r12)
        let r13 = w.observe(a, state: .unknown, now: at(100))
        #expect(!r13)
        #expect(w.cue(for: a) == nil && w.nextSettle == nil)
        _ = w.observe(a, state: .idle, now: at(101))
        let r14 = w.advance(now: at(101 + WatchAttention.settle))
        #expect(r14 == [a])
    }

    @Test func theCueStaysUntilTheColumnIsShownAndShowingReturnsItAndForgetsIt() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .idle, now: at(0))
        _ = w.advance(now: at(5))
        _ = w.observe(a, state: .working, now: at(100))               // it started another turn: the cue is still there
        #expect(w.cue(for: a) == .finished)
        let r15 = w.advance(now: at(200))
        #expect(r15.isEmpty && w.cue(for: a) == .finished)
        let r16 = w.show(a)
        #expect(r16 == .finished)
        #expect(!w.isHidden(a) && w.cue(for: a) == nil)
        let r17 = w.show(a)
        #expect(r17 == nil)
    }

    @Test func aLaterTurnEndingWhileTheCueIsStillUpUpdatesIt() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .idle, now: at(0)); _ = w.advance(now: at(5))
        #expect(w.cue(for: a) == .finished)
        _ = w.observe(a, state: .working, now: at(100))
        _ = w.observe(a, state: .blocked, now: at(110))
        let r18 = w.advance(now: at(110 + WatchAttention.settle))
        #expect(r18 == [a])
        #expect(w.cue(for: a) == .needsYou)
    }

    @Test func eachHiddenSessionKeepsItsOwnStateAndOnlySessionsStillInWatchStayHidden() {
        var w = WatchAttention()
        w.hide(a, state: .working); w.hide(b, state: .idle)
        _ = w.observe(a, state: .idle, now: at(0)); _ = w.observe(b, state: .idle, now: at(0))
        let r19 = w.advance(now: at(10))
        #expect(r19 == [a])
        #expect(w.cue(for: a) == .finished && w.cue(for: b) == nil && w.isHidden(b))
        let r20 = w.keep(only: [b])
        #expect(r20)
        #expect(!w.isHidden(a) && w.isHidden(b))
        let r21 = w.keep(only: [b])
        #expect(!r21)
    }

    @Test func hidingAgainStartsFromNothing() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .idle, now: at(0)); _ = w.advance(now: at(10))
        w.hide(a, state: .idle)
        #expect(w.cue(for: a) == nil && w.isHidden(a))
    }

    @Test func whatIsKeptIsTheSessionIdsAndAPendingCueAndNothingMore() throws {
        var w = WatchAttention()
        w.hide(a, state: .working); w.hide(b, state: .idle)
        _ = w.observe(a, state: .idle, now: at(0)); _ = w.advance(now: at(10))
        let data = try #require(w.encoded())
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(a) && text.contains(b) && text.contains("finished"))
        let back = WatchAttention.decode(data)
        #expect(back.isHidden(a) && back.isHidden(b) && back.cue(for: a) == .finished && back.cue(for: b) == nil)
        #expect(back.cueTime(for: a) == at(10))
        // After a launch nothing is known to be running: the first sighting of the session working says so.
        var again = back
        _ = again.observe(b, state: .working, now: at(20)); _ = again.observe(b, state: .idle, now: at(30))
        let r22 = again.advance(now: at(40))
        #expect(r22 == [b] && again.cue(for: b) == .finished)
    }

    // MARK: the replies waiting while hidden (the owner, 2026-11-19: a hidden session should count how many replies are pending, and the count starts again once it is shown)

    /// One turn of a hidden session: it works, then stops for good (the cue is raised once it has stayed stopped for `settle`). Returns the time the turn's cue was raised.
    @discardableResult
    private func turn(_ w: inout WatchAttention, _ session: String, from start: TimeInterval, ending state: AgentState = .idle) -> TimeInterval {
        _ = w.observe(session, state: .working, now: at(start))
        _ = w.observe(session, state: state, now: at(start + 5))
        _ = w.advance(now: at(start + 5 + WatchAttention.settle))
        return start + 5 + WatchAttention.settle
    }

    @Test func eachTurnThatEndsWhileHiddenIsOneReplyWaiting() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        #expect(w.pending(for: a) == 0 && w.pending(for: b) == 0)
        turn(&w, a, from: 0)
        #expect(w.pending(for: a) == 1)
        turn(&w, a, from: 100)
        turn(&w, a, from: 200, ending: .blocked)
        #expect(w.pending(for: a) == 3 && w.cue(for: a) == .needsYou)
        #expect(w.pending(for: b) == 0)                                  // a session that is not hidden has none
    }

    @Test func theCountStopsAtTheMostThatIsKept() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        var t = 0.0
        for _ in 0..<(WatchAttention.maxPending + 5) { turn(&w, a, from: t); t += 20 }
        #expect(w.pending(for: a) == WatchAttention.maxPending)
        #expect(WatchAttention.decode(w.encoded()).pending(for: a) == WatchAttention.maxPending)     // the same number after a relaunch
    }

    @Test func aTurnIsCountedOnceHoweverLongTheSessionStaysStoppedAfterIt() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .idle, now: at(0))
        _ = w.advance(now: at(WatchAttention.settle))
        for k in 1...20 { _ = w.observe(a, state: .idle, now: at(WatchAttention.settle + Double(k) * 10)); _ = w.advance(now: at(WatchAttention.settle + Double(k) * 10)) }
        #expect(w.pending(for: a) == 1)
    }

    @Test func aPauseBetweenToolCallsAddsNoReply() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        _ = w.observe(a, state: .idle, now: at(0)); _ = w.advance(now: at(1))
        _ = w.observe(a, state: .working, now: at(2))
        _ = w.advance(now: at(60))
        #expect(w.pending(for: a) == 0 && w.cue(for: a) == nil)
    }

    @Test func theCountStartsAgainWhenTheSessionIsShownAndWhenItIsHiddenAgain() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        turn(&w, a, from: 0); turn(&w, a, from: 100)
        #expect(w.pending(for: a) == 2)
        _ = w.show(a)
        #expect(w.pending(for: a) == 0 && !w.isHidden(a))
        w.hide(a, state: .idle)
        #expect(w.pending(for: a) == 0 && w.cue(for: a) == nil)
        turn(&w, a, from: 300)
        #expect(w.pending(for: a) == 1)                                  // only the turn since it was hidden again
        // hiding a session that is hidden already (the column's own button hides it only when it is shown) starts from nothing as well
        w.hide(a, state: .idle)
        #expect(w.pending(for: a) == 0)
    }

    @Test func eachHiddenSessionCountsItsOwn() {
        var w = WatchAttention()
        w.hide(a, state: .idle); w.hide(b, state: .idle)
        turn(&w, a, from: 0); turn(&w, a, from: 100); turn(&w, b, from: 150)
        #expect(w.pending(for: a) == 2 && w.pending(for: b) == 1)
        _ = w.show(a)
        #expect(w.pending(for: a) == 0 && w.pending(for: b) == 1)
    }

    @Test func theCountIsKeptWithTheCueAndAnOlderRecordOfACueStandsForOneReply() throws {
        var w = WatchAttention()
        w.hide(a, state: .idle); w.hide(b, state: .idle)
        turn(&w, a, from: 0); turn(&w, a, from: 100); turn(&w, a, from: 200)
        let data = try #require(w.encoded())
        let back = WatchAttention.decode(data)
        #expect(back.pending(for: a) == 3 && back.pending(for: b) == 0 && back.cue(for: a) == .finished)
        // what an earlier Conn wrote: a cue and no count
        let old = WatchAttention.decode(Data(#"{"v":1,"hidden":{"\#(a)":{"cue":"needsYou","at":1800000000},"\#(b)":{}}}"#.utf8))
        #expect(old.pending(for: a) == 1 && old.cue(for: a) == .needsYou && old.pending(for: b) == 0 && old.isHidden(b))
        // a count with no cue is nothing; a silly count is held to a sensible number
        let odd = WatchAttention.decode(Data(#"{"v":1,"hidden":{"\#(a)":{"count":7},"\#(b)":{"cue":"finished","count":-4}}}"#.utf8))
        #expect(odd.pending(for: a) == 0 && odd.pending(for: b) == 1)
        let huge = WatchAttention.decode(Data(#"{"v":1,"hidden":{"\#(a)":{"cue":"finished","count":99999999}}}"#.utf8))
        #expect(huge.pending(for: a) == 9999)
        // nothing but the number is written beside the id and the cue, and a session with no cue writes no count
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("reply") && !text.contains("Turn"))
        let none = try #require(WatchAttention.decode(data).encoded())
        #expect(String(decoding: none, as: UTF8.self).components(separatedBy: "count").count == 2)     // one session has a cue (and so a count), the other has none
    }

    @Test func unreadableOrForeignDataIsNothingHidden() {
        #expect(WatchAttention.decode(nil).isEmpty)
        #expect(WatchAttention.decode(Data("not json".utf8)).isEmpty)
        #expect(WatchAttention.decode(Data(#"{"v":2,"hidden":{"x":{}}}"#.utf8)).isEmpty)
        #expect(WatchAttention.decode(Data(#"{"v":1,"hidden":{"":{}}}"#.utf8)).isEmpty)
    }

    // MARK: a turn an alert began is no reply waiting

    /// One run of work seen from the start: hidden while idle, working at `from`, stopped at `to`, looked at again at `looked`. `start` is what the feed says began the run (it is asked only once the
    /// run has stayed stopped for `settle`); `asked` collects what it was asked.
    private func run(_ w: inout WatchAttention, _ session: String, from: TimeInterval = 0, to: TimeInterval = 5, stop: AgentState = .idle, looked: TimeInterval? = nil,
                     start: @escaping (Date) -> TurnStart, asked: UnsafeMutablePointer<[Date]>? = nil) -> Bool {
        let begin = { (s: String, since: Date) -> TurnStart in asked?.pointee.append(since); return start(since) }
        _ = w.observe(session, state: .working, now: at(from), startedBy: begin)
        _ = w.observe(session, state: stop, now: at(to), startedBy: begin)
        return w.observe(session, state: stop, now: at(looked ?? to + WatchAttention.settle), startedBy: begin)
    }

    @Test func aSessionTakenOutOfItsColumnIsForgottenAndOthersAreLeftAlone() {
        var w = WatchAttention()
        w.hide(a, state: .idle); w.hide(b, state: .idle)
        _ = run(&w, a, start: { _ in .message })
        let forgot = w.forget([a, "zzzzzzzz-0000-4000-8000-0000000000ff"])
        #expect(forgot)
        #expect(!w.isHidden(a) && w.pending(for: a) == 0 && w.cue(for: a) == nil && w.isHidden(b))
        let again = w.forget([a]), none = w.forget([])
        #expect(!again && !none)                        // nothing left to forget
    }

    @Test func aSessionKeptOutOfAnyColumnStillCountsTheTurnsThatEndWhileItIsHidden() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        let dropped = w.keep(only: [b])
        #expect(dropped && !w.isHidden(a))                               // dropped for want of a setup that can bring it back ...
        w.hide(a, state: .idle)
        let kept = w.keep(only: [a, b])
        #expect(!kept && w.isHidden(a))                                  // ... kept when one can
        let counted = run(&w, a, start: { _ in .message })
        #expect(counted && w.pending(for: a) == 1)
    }

    @Test func aRunOnlyAnAlertBeganRaisesNoCueAndCountsNoReply() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        let raised = run(&w, a, start: { _ in .alert })
        #expect(!raised && w.cue(for: a) == nil && w.pending(for: a) == 0)
        #expect(w.nextSettle == nil && w.isHidden(a))
        // the next run, a message's, counts: the alert's end left the session ready for it
        let next = run(&w, a, from: 100, to: 105, start: { _ in .message })
        #expect(next && w.cue(for: a) == .finished && w.pending(for: a) == 1)
    }

    @Test func aRunAMessageBeganCountsWhateverAlertsCameInIt() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        #expect(run(&w, a, start: { _ in .message }) && w.pending(for: a) == 1)
    }

    @Test func anAlertsRunThatEndsBlockedOnAPromptStillNeedsThePerson() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        let raised = run(&w, a, stop: .blocked, start: { _ in .alert })
        #expect(raised && w.cue(for: a) == .needsYou && w.pending(for: a) == 1)
    }

    @Test func anAlertsEndLeavesAnEarlierCueAndCountAsTheyWere() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        #expect(run(&w, a, start: { _ in .message }) && w.pending(for: a) == 1)
        let cueAt = w.cueTime(for: a)
        let raised = run(&w, a, from: 100, to: 105, start: { _ in .alert })
        #expect(!raised && w.pending(for: a) == 1 && w.cue(for: a) == .finished && w.cueTime(for: a) == cueAt)
    }

    @Test func aSessionAlreadyWorkingWhenHiddenHasNoKnownStartSoItsFirstTurnCountsAsItAlwaysDid() {
        var w = WatchAttention()
        w.hide(a, state: .working)
        var asked: [Date] = []
        let raised = run(&w, a, from: 0, to: 5, start: { _ in .alert }, asked: &asked)
        #expect(raised && w.pending(for: a) == 1 && asked.isEmpty)       // the feed is not even asked: when the run began is not known
        // the runs after it are seen from their start
        let next = run(&w, a, from: 100, to: 105, start: { _ in .alert })
        #expect(!next && w.pending(for: a) == 1)
    }

    @Test func theFeedIsAskedWhenTheRunWasSeenStartingAndNotBeforeTheEndHasSettled() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        var asked: [Date] = []
        let begin = { (s: String, since: Date) -> TurnStart in asked.append(since); return .message }
        _ = w.observe(a, state: .working, now: at(10), startedBy: begin)
        _ = w.observe(a, state: .idle, now: at(20), startedBy: begin)
        _ = w.observe(a, state: .idle, now: at(21), startedBy: begin)
        #expect(asked.isEmpty)                                             // not settled yet
        _ = w.observe(a, state: .idle, now: at(20 + WatchAttention.settle), startedBy: begin)
        #expect(asked == [at(10)])
    }

    @Test func aPauseBetweenToolCallsKeepsTheRunsStart() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        var asked: [Date] = []
        let begin = { (s: String, since: Date) -> TurnStart in asked.append(since); return .message }
        _ = w.observe(a, state: .working, now: at(10), startedBy: begin)
        _ = w.observe(a, state: .idle, now: at(12), startedBy: begin)
        _ = w.observe(a, state: .working, now: at(13), startedBy: begin)       // it carried on: the same run
        _ = w.observe(a, state: .idle, now: at(30), startedBy: begin)
        _ = w.advance(now: at(30 + WatchAttention.settle), startedBy: begin)
        #expect(asked == [at(10)] && w.pending(for: a) == 1)
    }

    @Test func aFeedThatHasNotCaughtUpIsWaitedForAndThenSaysItWasAnAlert() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        var says: TurnStart = .behind
        let begin = { (s: String, since: Date) -> TurnStart in says }
        _ = w.observe(a, state: .working, now: at(0), startedBy: begin)
        _ = w.observe(a, state: .idle, now: at(5), startedBy: begin)
        let t1 = at(5 + WatchAttention.settle)
        #expect(w.advance(now: t1, startedBy: begin).isEmpty && w.cue(for: a) == nil)
        #expect(w.nextSettle == t1.addingTimeInterval(WatchAttention.feedRecheck))     // looked at again soon
        says = .alert
        let t2 = t1.addingTimeInterval(WatchAttention.feedRecheck)
        #expect(w.advance(now: t2, startedBy: begin).isEmpty && w.cue(for: a) == nil && w.pending(for: a) == 0 && w.nextSettle == nil)
    }

    @Test func aFeedThatNeverCatchesUpCountsTheRunWhenTheWaitIsOver() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        let begin = { (s: String, since: Date) -> TurnStart in .behind }
        _ = w.observe(a, state: .working, now: at(0), startedBy: begin)
        _ = w.observe(a, state: .idle, now: at(5), startedBy: begin)
        var t = at(5 + WatchAttention.settle)
        var looks = 0
        while w.cue(for: a) == nil && looks < 100 {
            _ = w.advance(now: t, startedBy: begin)
            looks += 1
            guard w.cue(for: a) == nil, let next = w.nextSettle else { break }
            #expect(next > t && next <= at(5 + WatchAttention.settle + WatchAttention.feedGrace))      // never sooner than a recheck, never past the end of the wait
            t = next
        }
        #expect(w.cue(for: a) == .finished && w.pending(for: a) == 1 && w.cueTime(for: a) == at(5 + WatchAttention.settle + WatchAttention.feedGrace))
        #expect(looks <= Int(WatchAttention.feedGrace / WatchAttention.feedRecheck) + 2)
    }

    @Test func aRunThatWorksAgainWhileItsEndWaitsForTheFeedIsOneRun() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        let begin = { (s: String, since: Date) -> TurnStart in .behind }
        _ = w.observe(a, state: .working, now: at(0), startedBy: begin)
        _ = w.observe(a, state: .idle, now: at(5), startedBy: begin)
        _ = w.advance(now: at(5 + WatchAttention.settle), startedBy: begin)
        _ = w.observe(a, state: .working, now: at(10), startedBy: begin)        // it was only a pause
        #expect(w.nextSettle == nil && w.cue(for: a) == nil && w.pending(for: a) == 0)
    }

    @Test func aSessionTheFeedSaysNothingOfIsCountedAtOnceAsItAlwaysWas() {
        var w = WatchAttention()
        w.hide(a, state: .idle)
        #expect(run(&w, a, start: { _ in .unknown }) && w.pending(for: a) == 1)
        let defaulted = { () -> Bool in var x = WatchAttention(); x.hide(b, state: .idle); _ = x.observe(b, state: .working, now: at(0)); _ = x.observe(b, state: .idle, now: at(5)); return x.observe(b, state: .idle, now: at(5 + WatchAttention.settle)) }()
        #expect(defaulted)                                                  // no feed given at all
    }

    @Test func eachHiddenSessionIsToldApartByItsOwnStart() {
        var w = WatchAttention()
        w.hide(a, state: .idle); w.hide(b, state: .idle)
        let begin = { (s: String, since: Date) -> TurnStart in s == self.a ? .alert : .message }
        for s in [a, b] { _ = w.observe(s, state: .working, now: at(0), startedBy: begin); _ = w.observe(s, state: .idle, now: at(5), startedBy: begin) }
        let raised = w.advance(now: at(5 + WatchAttention.settle), startedBy: begin)
        #expect(raised == [b] && w.pending(for: a) == 0 && w.pending(for: b) == 1)
    }
}
