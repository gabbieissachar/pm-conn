// The sidebar-truth rows (ROADMAP L8, L22, L7, L16): the pure types, with no window, no server and no clock of their own.
import Testing
import Foundation
import ConnCore

private func agent(_ id: String, _ state: AgentState = .idle, name: String? = nil, cwd: String = "/work/proj", session: String? = nil,
                   harness: String = "claude", seq: Int? = nil, done: Int? = nil) -> Agent {
    Agent(pane: id, name: name ?? "agent \(id)", harness: harness, state: state, workspaceID: "w1", tabID: "w1:t\(id)", sessionID: session, cwd: cwd,
          stateChangeSeq: seq, completionSeq: done)
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("AgentMarks") struct AgentMarksTests {
    @Test func aWorkingAgentTurnsQuietExactlyAtTheThreshold() {
        let heard = t0
        func mark(_ after: TimeInterval) -> AgentMark {
            AgentMarks.classify(state: .working, heardAt: heard, link: .live, now: heard.addingTimeInterval(after), quietAfter: 240)
        }
        #expect(mark(0) == .live)
        #expect(mark(239.9) == .live)
        #expect(mark(240) == .quiet(since: heard))
        #expect(mark(3600) == .quiet(since: heard))
    }

    @Test func theDefaultThresholdIsFourMinutes() {
        #expect(AgentMarks.defaultQuietAfter == 240)
        #expect(AgentMarks.classify(state: .working, heardAt: t0, link: .live, now: t0.addingTimeInterval(239)) == .live)
        #expect(AgentMarks.classify(state: .working, heardAt: t0, link: .live, now: t0.addingTimeInterval(241)) == .quiet(since: t0))
    }

    @Test func onlyWorkingCanBeQuiet() {
        for state in [AgentState.idle, .done, .blocked, .unknown] {
            // Two days of silence is what an idle agent looks like.
            #expect(AgentMarks.classify(state: state, heardAt: t0, link: .live, now: t0.addingTimeInterval(2 * 86_400)) == .live, "\(state)")
        }
    }

    @Test func aLinkThatIsNotLiveMakesEveryRowLastKnownWithItsAge() {
        for state in AgentState.allCases {
            let m = AgentMarks.classify(state: state, heardAt: t0, link: .reconnecting("snapshot failed"), now: t0.addingTimeInterval(30))
            #expect(m == .lastKnown(since: t0), "\(state)")
        }
        #expect(AgentMarks.classify(state: .idle, heardAt: t0, link: .connecting, now: t0.addingTimeInterval(5)) == .lastKnown(since: t0))
    }

    @Test func aLastKnownRowWithNoHeardTimeFallsBackToWhenTheLinkLeft() {
        let left = t0.addingTimeInterval(-90)
        #expect(AgentMarks.classify(state: .working, heardAt: nil, link: .reconnecting("x"), linkSince: left, now: t0) == .lastKnown(since: left))
        #expect(AgentMarks.classify(state: .working, heardAt: nil, link: .reconnecting("x"), now: t0) == .lastKnown(since: t0))
    }

    @Test func aFixtureLinkAndAnAgentWithNoHeardTimeAreLive() {
        #expect(AgentMarks.classify(state: .working, heardAt: t0, link: .fixture, now: t0.addingTimeInterval(9999)) == .quiet(since: t0))
        #expect(AgentMarks.classify(state: .working, heardAt: nil, link: .live, now: t0.addingTimeInterval(9999)) == .live)
        #expect(AgentMarks.classify(state: .idle, heardAt: t0, link: .fixture, now: t0.addingTimeInterval(9999)) == .live)
    }

    // One long turn: Herdr says nothing after the state change, the session log is written all the way through.
    private func mark(state: AgentState = .working, heard: Date? = t0, written: Date?, link: HerdrStore.Link = .live, now: TimeInterval) -> AgentMark {
        AgentMarks.classify(state: state, heardAt: heard, writtenAt: written, link: link, now: t0.addingTimeInterval(now), quietAfter: 240)
    }

    @Test func aLogStillBeingWrittenKeepsTheRowLive() {
        #expect(mark(written: t0.addingTimeInterval(3540), now: 3600) == .live)
    }

    @Test func aSilentLogLetsTheRowGoQuietAtTheQuietTimeCountedFromTheLaterClock() {
        let written = t0.addingTimeInterval(100)
        #expect(mark(written: written, now: 339) == .live)
        #expect(mark(written: written, now: 340) == .quiet(since: written))
        // Herdr heard after the last write: its time is the later one.
        #expect(mark(heard: t0.addingTimeInterval(500), written: written, now: 740) == .quiet(since: t0.addingTimeInterval(500)))
    }

    @Test func anOldLogNeverMakesARowQuietSoonerAndNoLogChangesNothing() {
        #expect(mark(written: t0.addingTimeInterval(-9999), now: 239) == .live)
        #expect(mark(written: t0.addingTimeInterval(-9999), now: 240) == .quiet(since: t0))
        #expect(mark(written: nil, now: 239) == .live)
        #expect(mark(written: nil, now: 240) == .quiet(since: t0))
        #expect(mark(heard: nil, written: t0, now: 9999) == .live)
    }

    @Test func theLogDoesNotTouchOtherStatesOrALastKnownRow() {
        for state in [AgentState.idle, .done, .blocked, .unknown] {
            #expect(mark(state: state, written: t0, now: 9999) == .live, "\(state)")
        }
        #expect(mark(written: t0.addingTimeInterval(50), link: .reconnecting("x"), now: 60) == .lastKnown(since: t0))
    }

    @Test func agesAreWrittenAtEachBoundary() {
        #expect(AgeText.short(0) == "just now")
        #expect(AgeText.short(4.9) == "just now")
        #expect(AgeText.short(5) == "5 s")
        #expect(AgeText.short(59) == "59 s")
        #expect(AgeText.short(60) == "1 min")
        #expect(AgeText.short(240) == "4 min")
        #expect(AgeText.short(3599) == "59 min")
        #expect(AgeText.short(3600) == "1 h")
        #expect(AgeText.short(3900) == "1 h 5 min")
        #expect(AgeText.short(86_399) == "23 h 59 min")
        #expect(AgeText.short(86_400) == "1 d")
        #expect(AgeText.short(3 * 86_400 + 5000) == "3 d")
        #expect(AgeText.short(-10) == "just now")
        #expect(AgeText.ago(3) == "just now")
        #expect(AgeText.ago(180) == "3 min ago")
        #expect(AgeText.span(45) == "45 s")
        #expect(AgeText.span(80) == "1 min 20 s")
        #expect(AgeText.span(120) == "2 min")
        #expect(AgeText.span(7500) == "2 h 5 min")
    }

    @Test func liveQuietAndLastKnownRowsDifferByGlyphAndByWords() {
        let a = agent("w1:p1", .working)
        let live = AgentRowStatus.make(agent: a, mark: .live, promptShown: false, now: t0)
        let quiet = AgentRowStatus.make(agent: a, mark: .quiet(since: t0.addingTimeInterval(-360)), promptShown: false, now: t0)
        let last = AgentRowStatus.make(agent: a, mark: .lastKnown(since: t0.addingTimeInterval(-180)), promptShown: false, now: t0)
        #expect(live.glyph == .state(.working) && live.words == "working" && live.detail == nil)
        #expect(quiet.glyph == .quiet && quiet.words == "quiet 6 min" && quiet.detail == nil)
        #expect(last.glyph == .lastKnown && last.words == "reconnecting" && last.detail == "last known: working, 3 min ago")
        // Three marks, three glyphs, three sets of words: none relies on colour.
        #expect(live.glyph != quiet.glyph && quiet.glyph != last.glyph && live.glyph != last.glyph)
        #expect(Set([live.words, quiet.words, last.words]).count == 3)
        #expect(quiet.accessibility.contains("working") && quiet.accessibility.contains("6 min"))
        #expect(last.accessibility.contains("reconnecting") && last.accessibility.contains("last known"))
    }

    @Test func aLiveRowAtAPermissionPromptKeepsItsWords() {
        let a = agent("w1:p1", .blocked)
        #expect(AgentRowStatus.make(agent: a, mark: .live, promptShown: true, now: t0).words == "permission prompt")
        #expect(AgentRowStatus.make(agent: a, mark: .live, promptShown: false, now: t0).words == "needs you")
        // While the link is down the prompt is old news: the row says what it knew.
        #expect(AgentRowStatus.make(agent: a, mark: .lastKnown(since: t0), promptShown: true, now: t0).detail == "last known: needs you, just now")
    }
}

@Suite("LinkLadder") struct LinkLadderTests {
    private func statuses(link: HerdrStore.Link = .live, failure: LinkFailure? = nil, primary: PaneSession.State = .live, secondary: PaneSession.State = .idle,
                          verdict: StreamVerdict = .ok, reader: PageHealth = .ready, organizer: PageHealth = .ready, fixture: Bool = false) -> [Hop: HopStatus] {
        LadderInputs.all(link: link, failure: failure, primary: primary, secondary: secondary, verdict: verdict, reader: reader, organizer: organizer, fixture: fixture)
    }

    @Test func everythingFineIsFiveOks() {
        var tracker = LinkLadderTracker()
        let ladder = tracker.update(statuses(), now: t0)
        #expect(ladder.hops.map(\.hop) == Hop.allCases)
        // The Herdr hops and the stream are ok; the two pages are their last load, which is not the server's health today.
        #expect(ladder.hops.prefix(3).allSatisfy { $0.status == .ok })
        #expect(ladder.hops.suffix(2).allSatisfy { $0.status == .loaded })
        #expect(ladder.hops.allSatisfy { $0.status.kind == .ok })
        #expect(ladder.firstFailed == nil)
        #expect(ladder.headline(now: t0) == nil)
    }

    @Test func aMissingSocketFailsTheFirstHopAndLeavesTheOnesAfterItUnchecked() {
        var tracker = LinkLadderTracker()
        let s = statuses(link: .reconnecting("no socket for session x"), failure: LinkFailure(hop: .herdrSocket, reason: "no socket for session x"))
        let ladder = tracker.update(s, now: t0)
        #expect(ladder.state(.herdrSocket)?.status == .failed("no socket for session x"))
        #expect(ladder.state(.herdrSession)?.status == .unchecked("after the Herdr socket"))
        #expect(ladder.state(.paneStream)?.status == .unchecked("after the Herdr socket"))
        #expect(ladder.firstFailed?.hop == .herdrSocket)
        // The reader and the organizer do not travel through Herdr: their hops are their own.
        #expect(ladder.state(.reader)?.status == .loaded && ladder.state(.organizer)?.status == .loaded)
    }

    @Test func aSessionThatAnswersBadlyFailsTheSecondHopWithTheSocketOk() {
        var tracker = LinkLadderTracker()
        let s = statuses(link: .reconnecting("snapshot failed"), failure: LinkFailure(hop: .herdrSession, reason: "snapshot failed"))
        let ladder = tracker.update(s, now: t0)
        #expect(ladder.state(.herdrSocket)?.status == .ok)
        #expect(ladder.state(.herdrSession)?.status == .failed("snapshot failed"))
        #expect(ladder.state(.paneStream)?.status == .unchecked("after the Herdr session"))
        #expect(ladder.firstFailed?.hop == .herdrSession)
    }

    @Test func aReconnectingLinkWithNoRecordedFailureBlamesTheSession() {
        let h = LadderInputs.herdr(link: .reconnecting("connection closed"), failure: nil)
        #expect(h.socket == .ok && h.session == .failed("connection closed"))
    }

    @Test func connectingAndFixtureLinksCheckNothing() {
        #expect(LadderInputs.herdr(link: .connecting, failure: nil).socket == .unchecked("connecting"))
        #expect(LadderInputs.herdr(link: .fixture, failure: nil).session == .unchecked("fixture data"))
    }

    @Test func aDependentHopIsNeverOk() {
        for failure in [LinkFailure(hop: .herdrSocket, reason: "x"), LinkFailure(hop: .herdrSession, reason: "x")] {
            let s = statuses(link: .reconnecting("x"), failure: failure)
            #expect(s[.paneStream] != .ok)
            if failure.hop == .herdrSocket { #expect(s[.herdrSession] != .ok) }
        }
    }

    @Test func thePaneStreamReadsItsSessionsAndTheVerdict() {
        func stream(_ p: PaneSession.State, _ q: PaneSession.State = .idle, _ v: StreamVerdict = .ok) -> HopStatus {
            LadderInputs.stream(primary: p, secondary: q, verdict: v, herdrFailed: nil)
        }
        #expect(stream(.live) == .ok)
        #expect(stream(.idle, .live) == .ok)
        #expect(stream(.idle) == .unchecked("no pane open"))
        #expect(stream(.starting) == .unchecked("starting"))
        #expect(stream(.failed("observer exited")) == .failed("observer exited"))
        #expect(stream(.live, .reconnecting(attempt: 2, reason: "eof")) == .failed("reconnecting: eof"))
        #expect(stream(.live, .idle, .down("the herdr command did not answer")) == .failed("the herdr command did not answer"))
        #expect(stream(.live, .idle, .textOnly("requested")) == .unchecked("text panes: requested"))
        #expect(stream(.live, .idle, .untested("newer protocol")) == .ok)
    }

    @Test func aPageThatWasNeverOpenedIsUncheckedAndAFixtureHasNoServerToAsk() {
        #expect(LadderInputs.page(.notOpened, fixture: false) == .unchecked("not opened"))
        #expect(LadderInputs.page(.loading, fixture: false) == .unchecked("loading"))
        #expect(LadderInputs.page(.ready, fixture: false) == .loaded)
        #expect(LadderInputs.page(.failed("HTTP 502"), fixture: false) == .loadFailed("HTTP 502"))
        #expect(LadderInputs.page(.failed("HTTP 502"), fixture: true) == .unchecked("fixture data"))
    }

    @Test func sinceIsKeptWhileTheKindStaysAndRestartsWhenItChanges() {
        var tracker = LinkLadderTracker()
        func update(_ at: TimeInterval, _ s: HopStatus) -> HopState? {
            tracker.update([.herdrSocket: s], now: t0.addingTimeInterval(at)).state(.herdrSocket)
        }
        #expect(update(0, .ok)?.since == t0)
        #expect(update(10, .ok)?.since == t0)
        #expect(update(20, .failed("no socket"))?.since == t0.addingTimeInterval(20))
        // A new reason of the same kind is not a new state.
        #expect(update(30, .failed("snapshot failed"))?.since == t0.addingTimeInterval(20))
        #expect(update(40, .unchecked("connecting"))?.since == t0.addingTimeInterval(40))
        #expect(update(50, .ok)?.since == t0.addingTimeInterval(50))
    }

    @Test func theHeadlineNamesTheFirstFailedHopWithItsAgeAndTheLineSaysEachHop() {
        var tracker = LinkLadderTracker()
        let failing = statuses(link: .reconnecting("no socket for session x"), failure: LinkFailure(hop: .herdrSocket, reason: "no socket for session x"), reader: .notOpened)
        _ = tracker.update(failing, now: t0)
        let ladder = tracker.update(failing, now: t0.addingTimeInterval(12))
        #expect(ladder.headline(now: t0.addingTimeInterval(12)) == "Herdr socket failed for 12 s (no socket for session x)")
        #expect(ladder.headline(now: t0) == "Herdr socket failed just now (no socket for session x)")
        // The status bar's form leaves the reason out: it is one short line, and the ladder keeps the reason.
        #expect(ladder.headline(now: t0.addingTimeInterval(12), reason: false) == "Herdr socket failed for 12 s")
        #expect(ladder.line(.herdrSocket, now: t0.addingTimeInterval(12)) == "Herdr socket · failed for 12 s · no socket for session x")
        #expect(ladder.line(.herdrSession, now: t0.addingTimeInterval(12)) == "Herdr session · unchecked · after the Herdr socket")
        #expect(ladder.line(.reader, now: t0.addingTimeInterval(12)) == "Reader · unchecked · not opened")
        #expect(ladder.line(.organizer, now: t0.addingTimeInterval(120)) == "Organizer · last load ok for 2 min")
    }

    @Test func aPageHopSaysItIsTheLastLoadAndTheStatusBarNamesOnlyWhatFailsNow() {
        var tracker = LinkLadderTracker()
        // The reader's page failed to load an hour ago and nothing has asked its server since.
        let s = statuses(reader: .failed("HTTP 502"))
        _ = tracker.update(s, now: t0)
        let ladder = tracker.update(s, now: t0.addingTimeInterval(3600))
        let later = t0.addingTimeInterval(3600)
        #expect(ladder.state(.reader)?.status == .loadFailed("HTTP 502") && ladder.state(.reader)?.status.isCurrent == false)
        #expect(ladder.firstFailed?.hop == .reader)
        #expect(ladder.headline(now: later) == "Reader last load failed for 1 h (HTTP 502)")
        #expect(ladder.line(.reader, now: later) == "Reader · last load failed for 1 h · HTTP 502")
        // The status bar says only what is failing now: not a page that failed to load, however long ago.
        #expect(ladder.firstCurrentFailure == nil && ladder.headline(now: later, currentOnly: true) == nil)
        // A hop that is failing now is named first even when a page's last load failed.
        var other = LinkLadderTracker()
        let both = statuses(link: .reconnecting("x"), failure: LinkFailure(hop: .herdrSession, reason: "snapshot failed"), reader: .failed("HTTP 502"))
        let l2 = other.update(both, now: t0)
        #expect(l2.headline(now: t0, reason: false, currentOnly: true) == "Herdr session failed just now")
        #expect(l2.headline(now: t0, reason: false) == "Herdr session failed just now")
        // A page that loaded is not claimed to be ok, only that its last load was.
        #expect(HopStatus.loaded.word == "last load ok" && HopStatus.loaded.kind == .ok && !HopStatus.loaded.isCurrent)
        #expect(HopStatus.ok.isCurrent && HopStatus.failed("x").isCurrent && HopStatus.unchecked("x").isCurrent)
    }

    @Test func aMissingStatusReadsAsUncheckedNotAsOk() {
        var tracker = LinkLadderTracker()
        let ladder = tracker.update([:], now: t0)
        #expect(ladder.hops.count == 5 && ladder.hops.allSatisfy { $0.status.kind == .unchecked })
    }
}

@Suite("AgentReturn") struct AgentReturnTests {
    @Test func agentsWhosePaneIdsAreBackReturn() {
        let before = [agent("w1:p1"), agent("w1:p2"), agent("w1:p3")]
        let after = [agent("w1:p3"), agent("w1:p1")]
        let d = AgentReturn.diff(before: before, after: after)
        #expect(d.returned.map(\.pane) == ["w1:p1", "w1:p3"])
        #expect(d.notFound.map(\.pane) == ["w1:p2"])
    }

    @Test func anEmptyAfterMakesEveryoneNotFound() {
        let before = [agent("w1:p1"), agent("w1:p2")]
        let d = AgentReturn.diff(before: before, after: [])
        #expect(d.returned.isEmpty && d.notFound.count == 2)
        #expect(AgentReturn.diff(before: [], after: before) == AgentReturn.Diff(returned: [], notFound: []))
    }

    @Test func aChangedPaneIdIsFoundByTheHarnessSession() {
        let before = [agent("w1:p1", session: "11111111-aaaa")]
        let after = [agent("w2:p1", session: "11111111-aaaa")]
        let d = AgentReturn.diff(before: before, after: after)
        #expect(d.returned.map(\.pane) == ["w1:p1"] && d.notFound.isEmpty)
        // No session on one side: the session cannot match.
        #expect(AgentReturn.diff(before: before, after: [agent("w2:p1", name: "other", cwd: "/elsewhere")]).notFound.count == 1)
    }

    @Test func aChangedPaneIdAndSessionIsFoundByANameAndFolderThatAreUnique() {
        let before = [agent("w1:p1", name: "builder", cwd: "/work/a", session: "s1"), agent("w1:p2", name: "docs", cwd: "/work/b", session: "s2")]
        let after = [agent("w3:p1", name: "builder", cwd: "/work/a", session: "s9")]
        let d = AgentReturn.diff(before: before, after: after)
        #expect(d.returned.map(\.pane) == ["w1:p1"] && d.notFound.map(\.pane) == ["w1:p2"])
    }

    @Test func twoAgentsWithOneNameAndFolderMatchNothingByName() {
        let before = [agent("w1:p1", name: "twin", cwd: "/work/a"), agent("w1:p2", name: "twin", cwd: "/work/a")]
        let after = [agent("w5:p1", name: "twin", cwd: "/work/a"), agent("w5:p2", name: "twin", cwd: "/work/a")]
        let d = AgentReturn.diff(before: before, after: after)
        #expect(d.returned.isEmpty && d.notFound.count == 2)
        // One twin on one side only is still ambiguous on the other side.
        #expect(AgentReturn.diff(before: before, after: [agent("w5:p1", name: "twin", cwd: "/work/a")]).returned.isEmpty)
    }

    @Test func aPaneIdMatchIsTakenBeforeASessionMatch() {
        let before = [agent("w1:p1", session: "s1"), agent("w1:p2", session: "s2")]
        // The pane ids swapped their sessions: the ids win, nothing is "not found".
        let after = [agent("w1:p1", session: "s2"), agent("w1:p2", session: "s1")]
        let d = AgentReturn.diff(before: before, after: after)
        #expect(d.returned.count == 2 && d.notFound.isEmpty)
    }

    @Test func agentsAddedWhileAwayAreNotNews() {
        let d = AgentReturn.diff(before: [agent("w1:p1")], after: [agent("w1:p1"), agent("w9:p9")])
        #expect(d.returned.count == 1 && d.notFound.isEmpty)
    }

    private func report(before: [Agent], after: [Agent], outage: TimeInterval = 80, carried: [MissingAgent] = []) -> RestartReport {
        RestartReport.make(lastGood: before, fresh: after, outageBegan: t0, endedAt: t0.addingTimeInterval(outage), carried: carried)
    }

    @Test func theReportCountsAndDatesEachMissingAgentByWhenTheOutageBegan() {
        let before = (1...4).map { agent("w1:p\($0)") }
        let r = report(before: before, after: [agent("w1:p1"), agent("w1:p4")])
        #expect(r.before == 4 && r.missing.map(\.id) == ["w1:p2", "w1:p3"])
        #expect(r.missing.allSatisfy { $0.lastSeen == t0 })
        #expect(r.outageSeconds == 80)
        #expect(r.headline(stillMissing: 2) == "Back after 1 min 20 s: 2 of 4 agents returned, 2 not found")
        #expect(r.headline(stillMissing: 0) == "Back after 1 min 20 s: 4 of 4 agents returned")
    }

    @Test func anAgentThatReturnsLaterLeavesTheNotFoundList() {
        let before = (1...3).map { agent("w1:p\($0)") }
        let r = report(before: before, after: [])
        #expect(r.stillMissing(in: []).count == 3)
        #expect(r.stillMissing(in: [agent("w1:p2")]).map(\.id) == ["w1:p1", "w1:p3"])
        #expect(r.stillMissing(in: before).isEmpty)
    }

    @Test func anAgentStillMissingFromTheLastOutageStaysListedAfterTheNextOne() {
        let first = report(before: [agent("w1:p1"), agent("w1:p2")], after: [agent("w1:p1")])
        #expect(first.missing.map(\.id) == ["w1:p2"])
        // A second outage: the snapshot taken when it began holds only p1, and p2 is still not found afterwards.
        let second = report(before: [agent("w1:p1")], after: [], carried: first.missing)
        #expect(second.missing.map(\.id) == ["w1:p1", "w1:p2"] && second.before == 2)
        // If p2 reported again before the second outage ended, it is not carried.
        let third = report(before: [agent("w1:p1")], after: [agent("w1:p2")], carried: first.missing)
        #expect(third.missing.map(\.id) == ["w1:p1"])
    }

    @Test func theStripShowsWhileAnythingIsMissingAndForHalfAMinuteAfterARealOutage() {
        let all = (1...3).map { agent("w1:p\($0)") }
        let lost = report(before: all, after: [agent("w1:p1")], outage: 2)
        let end = lost.endedAt
        // Missing agents keep it on, however short the outage and however long ago.
        #expect(ReturnPolicy.shows(report: lost, now: end.addingTimeInterval(3600), snapshot: [agent("w1:p1")]))
        // All back after a 2 second blink: nothing to say.
        let blink = report(before: all, after: all, outage: 2)
        #expect(!ReturnPolicy.shows(report: blink, now: blink.endedAt, snapshot: all))
        // All back after a real outage: for 30 seconds.
        let real = report(before: all, after: all, outage: 5)
        #expect(ReturnPolicy.shows(report: real, now: real.endedAt.addingTimeInterval(29), snapshot: all))
        #expect(!ReturnPolicy.shows(report: real, now: real.endedAt.addingTimeInterval(30), snapshot: all))
        // The last missing agent returning ends the "missing" reason; what is left is the half minute after the outage.
        let wasMissing = report(before: all, after: [], outage: 60)
        #expect(ReturnPolicy.shows(report: wasMissing, now: wasMissing.endedAt.addingTimeInterval(10), snapshot: all))
        #expect(!ReturnPolicy.shows(report: wasMissing, now: wasMissing.endedAt.addingTimeInterval(31), snapshot: all))
    }
}

@Suite("SeenMarks") struct SeenMarksTests {
    private let session = "demo"

    @Test func onlyADoneAgentCanBeMarked() {
        var marks = SeenMarks()
        for state in [AgentState.working, .idle, .blocked, .unknown] {
            let marked = marks.markSeen(agent("w1:p1", state, seq: 3, done: 3), herdrSession: session)
            #expect(marked == false, "\(state)")
        }
        #expect(marks.isEmpty)
        let marked = marks.markSeen(agent("w1:p1", .done, seq: 3, done: 3), herdrSession: session)
        #expect(marked && !marks.isEmpty)
    }

    @Test func aSeenFinishShowsAsIdleAndTheTabAndSpaceFollow() {
        var snap = Snapshot()
        snap.agents = [agent("w1:p1", .done, seq: 5, done: 5), agent("w1:p2", .done, seq: 6, done: 6)]
        snap.workspaces = [Workspace(id: "w1", label: "w", number: 1, state: .done, tabCount: 2, paneCount: 2)]
        snap.tabs = [HerdrTab(id: "w1:tw1:p1", workspaceID: "w1", label: "t", number: 1, state: .done, paneCount: 1)]
        var marks = SeenMarks()
        marks.markSeen(snap.agents[0], herdrSession: session)
        let shown = snap.showingSeen(marks, herdrSession: session)
        #expect(shown.agent("w1:p1")?.state == .idle)
        #expect(shown.agent("w1:p2")?.state == .done)
        #expect(shown.workspace("w1")?.state == .done)            // the other finish still counts
        marks.markSeen(snap.agents[1], herdrSession: session)
        let both = snap.showingSeen(marks, herdrSession: session)
        #expect(both.workspace("w1")?.state == .idle)
        // Nothing marked: the very same snapshot.
        #expect(snap.showingSeen(SeenMarks(), herdrSession: session) == snap)
    }

    @Test func theCountsIgnoreASeenAgentAndNeverAHiddenBlockedOne() {
        var snap = Snapshot()
        snap.agents = [agent("w1:p1", .done, seq: 5, done: 5), agent("w1:p2", .blocked, seq: 6), agent("w1:p3", .done, seq: 7, done: 7)]
        var marks = SeenMarks()
        marks.markSeen(snap.agents[0], herdrSession: session)
        _ = marks.markSeen(snap.agents[1], herdrSession: session)         // refused: blocked
        let shown = snap.showingSeen(marks, herdrSession: session)
        #expect(shown.prioritized.filter { $0.state.waitsOnCaptain }.map(\.pane) == ["w1:p2", "w1:p3"])
        #expect(shown.nextWaiting(after: .local("w1:p2"))?.pane == "w1:p3")
        #expect(shown.nextWaiting(after: .local("w1:p3"))?.pane == "w1:p2")
    }

    @Test func aNewFinishOrAnotherStateClearsTheMark() {
        var marks = SeenMarks()
        let first = agent("w1:p1", .done, session: "s1", seq: 5, done: 5)
        marks.markSeen(first, herdrSession: session)
        #expect(marks.isSeen(first, herdrSession: session))
        // Working again: the mark goes, and when it finishes again with a new number it is not seen.
        let wentWorking = marks.observe([agent("w1:p1", .working, session: "s1", seq: 8)], herdrSession: session)
        #expect(wentWorking && marks.isEmpty)
        let second = agent("w1:p1", .done, session: "s1", seq: 9, done: 9)
        #expect(!marks.isSeen(second, herdrSession: session))
        // Same state but a new finish number (idle in between went unseen): the number is the identity.
        marks.markSeen(first, herdrSession: session)
        #expect(!marks.isSeen(second, herdrSession: session))
        let finishedAgain = marks.observe([second], herdrSession: session)
        #expect(finishedAgain && marks.isEmpty)
    }

    @Test func aGoneAgentOrAnotherHarnessSessionDropsTheMarkButAnotherHerdrSessionIsLeftAlone() {
        var marks = SeenMarks()
        let a = agent("w1:p1", .done, session: "s1", seq: 5, done: 5)
        marks.markSeen(a, herdrSession: session)
        marks.markSeen(a, herdrSession: "other")
        let goneChanged = marks.observe([], herdrSession: session)         // the pane is gone: a restart
        #expect(goneChanged)
        #expect(!marks.isSeen(a, herdrSession: session))
        #expect(marks.isSeen(a, herdrSession: "other"))
        marks.markSeen(a, herdrSession: session)
        let otherSession = marks.observe([agent("w1:p1", .done, session: "s2", seq: 5, done: 5)], herdrSession: session)
        #expect(otherSession)
        #expect(marks.isSeen(a, herdrSession: "other") && !marks.isSeen(a, herdrSession: session))
        // Nothing to observe, nothing changes.
        var empty = SeenMarks()
        let nothing = empty.observe([a], herdrSession: session)
        #expect(!nothing)
    }

    @Test func theFinishNumberFallsBackToTheStateChangeNumber() {
        #expect(SeenMarks.number(of: agent("w1:p1", .done, seq: 4, done: 9)) == 9)
        #expect(SeenMarks.number(of: agent("w1:p1", .done, seq: 4, done: nil)) == 4)
        #expect(SeenMarks.number(of: agent("w1:p1", .done)) == nil)
        var marks = SeenMarks()
        let a = agent("w1:p1", .done, seq: 4)
        marks.markSeen(a, herdrSession: session)
        #expect(marks.isSeen(a, herdrSession: session))
        #expect(!marks.isSeen(agent("w1:p1", .done, seq: 12), herdrSession: session))
    }

    @Test func aMarkOnAnAgentWithNoNumberIsMemoryOnlyAndNeverSaved() {
        var marks = SeenMarks()
        let a = agent("w1:p1", .done)
        let marked = marks.markSeen(a, herdrSession: session)
        #expect(marked && marks.isSeen(a, herdrSession: session))
        #expect(marks.encoded.isEmpty)
        // It goes on the first observed change.
        let dropped = marks.observe([agent("w1:p1", .idle)], herdrSession: session)
        #expect(dropped && marks.isEmpty)
        // And a decode never brings one back.
        let sneaky = ["demo\u{1F}w1:p1\u{1F}\u{1F}none": 1_800_000_000.0]
        #expect(SeenMarks(decoding: sneaky, now: t0).isEmpty)
    }

    @Test func theMarksRoundTripThroughThePreferences() {
        var marks = SeenMarks()
        marks.markSeen(agent("w1:p1", .done, session: "s1", seq: 5, done: 5), herdrSession: session, at: t0)
        marks.markSeen(agent("w1:p2", .done, session: "s2", seq: 6, done: 6), herdrSession: session, at: t0)
        let saved: [String: Any] = marks.encoded
        let back = SeenMarks(decoding: saved, now: t0.addingTimeInterval(60))
        #expect(back == marks)
        #expect(back.isSeen(agent("w1:p1", .done, session: "s1", seq: 5, done: 5), herdrSession: session))
        // Junk is ignored.
        #expect(SeenMarks(decoding: ["a": "not a time", "b": "7"], now: t0).marked.isEmpty)
        #expect(SeenMarks(decoding: nil).isEmpty)
    }

    @Test func marksAreKeptToTwoHundredAndThirtyDays() {
        var marks = SeenMarks()
        for i in 0..<250 {
            marks.markSeen(agent("w1:p\(i)", .done, seq: i + 1, done: i + 1), herdrSession: session, at: t0.addingTimeInterval(TimeInterval(i)))
        }
        #expect(marks.marked.count == 200)
        // The newest survive, the oldest go.
        #expect(marks.isSeen(agent("w1:p249", .done, seq: 250, done: 250), herdrSession: session))
        #expect(!marks.isSeen(agent("w1:p0", .done, seq: 1, done: 1), herdrSession: session))
        var aged = SeenMarks()
        aged.markSeen(agent("w1:p1", .done, seq: 1, done: 1), herdrSession: session, at: t0)
        aged.markSeen(agent("w1:p2", .done, seq: 2, done: 2), herdrSession: session, at: t0.addingTimeInterval(29 * 86_400))
        aged.prune(now: t0.addingTimeInterval(31 * 86_400))
        #expect(!aged.isSeen(agent("w1:p1", .done, seq: 1, done: 1), herdrSession: session))
        #expect(aged.isSeen(agent("w1:p2", .done, seq: 2, done: 2), herdrSession: session))
        // A saved mark older than 30 days is dropped on load.
        #expect(SeenMarks(decoding: aged.encoded, now: t0.addingTimeInterval(70 * 86_400)).isEmpty)
    }

    @Test func aSeenAgentAtAPermissionPromptReadsBlocked() {
        var snap = Snapshot()
        snap.agents = [agent("w1:p1", .done, seq: 5, done: 5)]
        snap.workspaces = [Workspace(id: "w1", label: "w", number: 1, state: .done, tabCount: 1, paneCount: 1)]
        var marks = SeenMarks()
        marks.markSeen(snap.agents[0], herdrSession: session)
        #expect(snap.shown(prompts: [], seen: marks, herdrSession: session).agent("w1:p1")?.state == .idle)
        #expect(snap.shown(prompts: ["w1:p1"], seen: marks, herdrSession: session).agent("w1:p1")?.state == .blocked)
        // The order is seen first, then prompts: the same two inputs the other way round would leave the agent done.
        #expect(snap.shown(prompts: ["w1:p1"], seen: SeenMarks(), herdrSession: session).agent("w1:p1")?.state == .done)
    }
}
