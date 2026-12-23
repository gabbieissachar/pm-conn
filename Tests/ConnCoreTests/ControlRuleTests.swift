import Testing
import Foundation
@testable import ConnCore

private func agent(_ id: String = "w1:p1", harness: String = "claude", state: AgentState = .working, name: String = "worker") -> Agent {
    Agent(pane: id, name: name, harness: harness, state: state, workspaceID: "w1", tabID: "w1:t1", sessionID: nil, cwd: "/tmp")
}

private func snapshot(_ agents: [Agent]) -> Snapshot {
    var s = Snapshot()
    s.agents = agents
    s.paneIDs = agents.map(\.pane)
    return s
}

@Suite("Control keys: the allow list") struct ControlKeysTests {
    @Test func theKeysAreHerdrsOwnLogicalNames() {
        #expect(ControlKey.allowedNames == ["up", "down", "enter", "esc", "1", "2", "3", "y", "n", "ctrl+c", "ctrl+u"])
        #expect(ControlKey.parse("esc") == .esc && ControlKey.parse("ctrl+c") == .ctrlC && ControlKey.parse("1") == .one)
    }

    @Test func aNameOffTheListIsRefusedWithTheListInTheMessage() {
        for bad in ["nonsense", "escape", "Esc", "ctrl+d", "ctrl+z", "4", "Y", "tab", "backspace", "", "esc enter", "f1", "ctrl+c; rm"] {
            let why = ControlKey.refusal(for: [bad])
            #expect(why != nil, "\(bad) must be refused")
            #expect(why?.contains("up, down, enter, esc, 1, 2, 3, y, n, ctrl+c") == true)
        }
        #expect(ControlKey.refusal(for: ["esc"]) == nil)
        #expect(ControlKey.refusal(for: ["ctrl+c"]) == nil)
    }

    @Test func oneKeyPerRequest() {
        #expect(ControlKey.refusal(for: []) == "No key to send.")
        #expect(ControlKey.refusal(for: ["esc", "esc"]) == "One key at a time: 2 were given.")
        #expect(ControlKey.refusal(for: ["esc", "nonsense"]) != nil)
    }

    @Test func aLongNameIsClippedInTheMessage() {
        let why = ControlKey.refusal(for: [String(repeating: "x", count: 500)]) ?? ""
        #expect(why.count < 200)
    }

    @Test func eachKeyHasALabelForAButtonAndAReceipt() {
        #expect(ControlKey.allCases.map(\.label) == ["\u{2191}", "\u{2193}", "Enter", "Esc", "1", "2", "3", "Y", "N", "Ctrl+C", "Ctrl+U"])
    }
}

@Suite("Interrupt table: how each harness is stopped") struct InterruptTableTests {
    @Test func aSingleEscapeStopsTheHarnessesFirstmateVerified() {
        for h in ["claude", "codex", "pi", "omp", "kimi", "cursor", "gemini", "rovo", "agy", "antigravity_cli", "commandcode", "cortex", "kiro"] {
            #expect(InterruptTable.plan(forHarness: h) == InterruptPlan(presses: [.esc]), "\(h)")
        }
    }

    @Test func grokCancelsOnCtrlCBecauseItsEscapeOnlyMovesFocus() {
        #expect(InterruptTable.plan(forHarness: "grok") == InterruptPlan(presses: [.ctrlC]))
    }

    @Test func openCodeTakesADoubleEscapeWithAGap() {
        let p = InterruptTable.plan(forHarness: "opencode")
        #expect(p?.presses == [.esc, .esc])
        #expect(p?.gap == 0.2)
    }

    @Test func museRestoresThePromptSoCtrlUFollows() {
        #expect(InterruptTable.plan(forHarness: "muse")?.presses == [.esc, .ctrlU])
    }

    @Test func theHarnessNameIsReadWithoutCaseOrPadding() {
        #expect(InterruptTable.plan(forHarness: " Claude ") == InterruptPlan(presses: [.esc]))
        #expect(InterruptTable.plan(forHarness: "GROK")?.presses == [.ctrlC])
    }

    @Test func devinHasAnArmedPlanAndNoOtherHarnessDoes() {
        let p = InterruptTable.plan(forHarness: "devin")
        #expect(p?.presses == [.esc, .esc])
        #expect(p?.gap == 0.5)                                       // fm_control_interrupt_press_gap: several times Devin's idle double-tap window
        #expect(p?.arm?.signal == "esc again to interrupt")
        #expect(p?.arm?.wait == 3)
        #expect(p?.arm?.hazards.contains("Revert to step:") == true && p?.arm?.hazards.contains("\u{21B5} revert") == true)
        for h in ["claude", "codex", "opencode", "grok", "muse", "commandcode"] { #expect(InterruptTable.plan(forHarness: h)?.arm == nil, "\(h) presses blind") }
    }

    @Test func polytokenAndStrangersGetNothingAndTheReasonIsSaid() {
        #expect(InterruptTable.plan(forHarness: "polytoken") == nil)
        #expect(InterruptTable.refusal(for: "polytoken").contains("no stop key"))
        for h in ["copilot", "droid", "kilo", "hermes", "qodercli", "qwen", "mastracode", "agent", "", "bash"] {
            #expect(InterruptTable.plan(forHarness: h) == nil, "\(h)")
        }
        #expect(InterruptTable.refusal(for: "droid") == "Conn has no verified stop key for droid.")
        #expect(InterruptTable.refusal(for: "").contains("does not know which agent"))
    }

    @Test func everyPressInEveryPlanIsOnTheAllowList() {
        for h in ["claude", "codex", "pi", "pi-signed", "omp", "grok", "kimi", "cursor", "gemini", "muse", "rovo", "agy", "antigravity_cli", "commandcode", "cortex", "kiro", "opencode"] {
            let plan = InterruptTable.plan(forHarness: h)
            #expect(plan != nil, "\(h) has a plan")
            for k in plan?.presses ?? [] { #expect(ControlKey.refusal(for: [k.herdrName]) == nil) }
        }
    }

    @Test func aPlanSaysWhatItPressesForTheReceipt() {
        #expect(InterruptTable.plan(forHarness: "devin")?.label == "Esc Esc")
        #expect(InterruptTable.plan(forHarness: "opencode")?.label == "Esc Esc")
        #expect(InterruptTable.plan(forHarness: "grok")?.label == "Ctrl+C")
    }
}

@Suite("Control gate") struct ControlGateTests {
    let on = WritePolicy(writableSessions: ["demo"])

    @Test func sendingOffRefusesFirstEvenForAnAgentThatCouldBeStopped() {
        let r = ControlGate.check(.interrupt, agent: agent(), session: "demo", policy: .observeOnly, pending: nil)
        #expect(r == .failure(ControlRefusal("Sending to demo is off. Turn it on from the status bar to send keys.")))
        // Another session on the list does not help.
        let other = ControlGate.check(.interrupt, agent: agent(), session: "demo", policy: WritePolicy(writableSessions: ["fake"]), pending: nil)
        #expect(other == .failure(ControlRefusal("Sending to demo is off. Turn it on from the status bar to send keys.")))
    }

    @Test func aWorkingAgentOnAnAllowedSessionPassesWithItsHarnessPlan() throws {
        let ok = try ControlGate.check(.interrupt, agent: agent(harness: "opencode"), session: "demo", policy: on, pending: nil).get()
        #expect(ok.presses == [.esc, .esc] && ok.gap == 0.2 && ok.operation == .interrupt)
        #expect(try ControlGate.check(.interrupt, agent: agent(harness: "grok"), session: "demo", policy: on, pending: nil).get().presses == [.ctrlC])
    }

    @Test func onlyAWorkingAgentCanBeStopped() {
        for s in [AgentState.idle, .done, .blocked, .unknown] {
            let r = ControlGate.check(.interrupt, agent: agent(state: s), session: "demo", policy: on, pending: nil)
            #expect(r == .failure(ControlRefusal("This agent is \(s.label), not working: there is nothing to stop.")))
        }
    }

    @Test func aGoneAgentIsRefused() {
        #expect(ControlGate.check(.interrupt, agent: nil, session: "demo", policy: on, pending: nil) == .failure(ControlRefusal("That agent is no longer in the session.")))
    }

    @Test func oneControlAtATimePerAgent() {
        var l = ControlLedger()
        let a = agent()
        let rec = l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: Date(timeIntervalSince1970: 100))
        let r = ControlGate.check(.interrupt, agent: a, session: "demo", policy: on, pending: l.pending(for: a.id))
        #expect(r == .failure(ControlRefusal("An earlier control for this agent is still waiting for Herdr to report a change.")))
        #expect(rec.status == .submitted)
    }

    @Test func devinPassesWithItsArmedPlanAndIsStillOnlyStoppedWhileWorking() throws {
        let ok = try ControlGate.check(.interrupt, agent: agent(harness: "devin"), session: "demo", policy: on, pending: nil).get()
        #expect(ok.presses == [.esc, .esc] && ok.gap == 0.5 && ok.arm == .devin)
        // An Escape on an idle Devin opens its revert picker: the gate keeps refusing anything that is not working.
        let idle = ControlGate.check(.interrupt, agent: agent(harness: "devin", state: .idle), session: "demo", policy: on, pending: nil)
        #expect(idle == .failure(ControlRefusal("This agent is idle, not working: there is nothing to stop.")))
        #expect(try ControlGate.check(.interrupt, agent: agent(harness: "claude"), session: "demo", policy: on, pending: nil).get().arm == nil)
    }

    @Test func anAgentWithoutAVerifiedKeyIsRefusedWithTheReason() {
        let p = ControlGate.check(.interrupt, agent: agent(harness: "polytoken"), session: "demo", policy: on, pending: nil)
        guard case .failure(let f) = p else { Issue.record("polytoken must be refused"); return }
        #expect(f.message.contains("no stop key"))
        let d = ControlGate.check(.interrupt, agent: agent(harness: "droid"), session: "demo", policy: on, pending: nil)
        #expect(d == .failure(ControlRefusal("Conn has no verified stop key for droid.")))
    }
}

@Suite("Control ledger: a receipt from submitted to resolved or unresolved") struct ControlLedgerTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func aReceiptExistsBeforeAnythingIsSentAndNamesItsTarget() {
        var l = ControlLedger()
        let a = agent("w2:p3", harness: "grok", name: "builder")
        let r = l.begin(.interrupt, agent: a, session: "demo", presses: [.ctrlC], now: at(0), id: "ctl-1")
        #expect(r.id == "ctl-1" && r.session == "demo" && r.agent == .local("w2:p3") && r.harness == "grok" && r.agentName == "builder")
        #expect(r.stateAtSubmit == .working && r.presses == [.ctrlC])
        #expect(r.submittedAt == at(0) && r.deadline == at(ControlLedger.defaultTimeout))
        #expect(r.status == .submitted && r.isPending && r.finishedAt == nil)
        #expect(l.pending(for: .local("w2:p3"))?.id == "ctl-1" && l.hasPending && l.nextDeadline == at(20))
    }

    @Test func deliveryIsNotTheResultSoItStaysPendingUntilHerdrsStateMoves() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0.2))
        l.finishDelivery("c", .delivered, now: at(0.3))
        #expect(l.record("c")?.status == .delivered(at: at(0.3)))
        l.observe(snapshot([a]), now: at(5))                                  // still working
        #expect(l.record("c")?.isPending == true)
        l.observe(snapshot([agent(state: .idle)]), now: at(7))               // Herdr reports the change: the authoritative result
        #expect(l.record("c")?.status == .resolved(.init(from: .working, to: .idle, at: at(7))))
        #expect(l.record("c")?.finishedAt == at(7) && !l.hasPending && l.nextDeadline == nil)
    }

    @Test func aStateChangeBeforeTheAnswerToTheSendResolvesWhenTheAnswerArrives() {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent(), session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([agent(state: .idle)]), now: at(0.1))              // Herdr's snapshot beat the reply to the send
        #expect(l.record("c")?.status == .submitted)                          // not resolved by a state alone: delivery is not known yet
        l.finishDelivery("c", .delivered, now: at(0.2))
        #expect(l.record("c")?.status == .resolved(.init(from: .working, to: .idle, at: at(0.2))))
    }

    @Test func noChangeByTheDeadlineIsUnresolvedNotFailed() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.1))
        l.advance(now: at(19.9))
        #expect(l.record("c")?.isPending == true)
        l.advance(now: at(20))
        #expect(l.record("c")?.status == .unresolved(.stateUnchanged(.working), at: at(20)))
        #expect(l.record("c")?.finishedAt == at(20) && !l.hasPending)
        // An unresolved receipt stays on its row long after a resolved one would have gone, until it is dismissed.
        #expect(l.latest(for: a.id, now: at(600))?.id == "c")
        l.dismiss("c")
        #expect(l.latest(for: a.id, now: at(600)) == nil)
    }

    @Test func aLateStateChangeResolvesAnUnresolvedControlAndIsMarkedLate() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.1))
        l.advance(now: at(20))
        l.observe(snapshot([agent(state: .idle)]), now: at(31))
        guard case .resolved(let o)? = l.record("c")?.status else { Issue.record("must resolve late"); return }
        #expect(o == .init(from: .working, to: .idle, at: at(31)))
        let line = ControlReceiptText.line(for: l.record("c")!, now: at(31))
        #expect(line.title == "Stopped late, after 31 s: was working, now idle." && line.tone == .good)
    }

    @Test func aStateChangeLongAfterTheDeadlineIsNotClaimed() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.1))
        l.advance(now: at(20))
        l.observe(snapshot([agent(state: .idle)]), now: at(20 + ControlLedger.lateWindow + 1))
        #expect(l.record("c")?.status == .unresolved(.stateUnchanged(.working), at: at(20)))
    }

    @Test func aSendHerdrNeverAnsweredIsUnresolvedBecauseTheKeyMayHaveArrived() {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent(), session: "demo", presses: [.esc], now: at(0), id: "c")
        l.finishDelivery("c", .unknown("no reply within 5 s"), now: at(5))
        #expect(l.record("c")?.status == .unresolved(.deliveryUnknown("no reply within 5 s"), at: at(5)))
        // A state change after that is not claimed: nothing says the key arrived.
        l.observe(snapshot([agent(state: .idle)]), now: at(6))
        #expect(l.record("c")?.status == .unresolved(.deliveryUnknown("no reply within 5 s"), at: at(5)))
    }

    @Test func aSubmittedControlStillWaitingAtItsDeadlineIsUnresolvedToo() {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent(), session: "demo", presses: [.esc], now: at(0), id: "c")
        l.advance(now: at(20))
        #expect(l.record("c")?.status == .unresolved(.deliveryUnknown("Herdr did not answer the send within 20 seconds"), at: at(20)))
    }

    @Test func aRefusalByHerdrBeforeAnythingWasWrittenIsFailed() {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent(), session: "demo", presses: [.esc], now: at(0), id: "c")
        l.finishDelivery("c", .failed("Herdr refused the request (pane_not_found): no such pane"), now: at(0.2))
        #expect(l.record("c")?.status == .failed("Herdr refused the request (pane_not_found): no such pane", at: at(0.2)))
        #expect(!l.hasPending)
    }

    @Test func whileHerdrIsUnreachableTheDeadlineSaysSoInsteadOfBlamingTheAgent() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.1))
        l.advance(now: at(20), down: [.local])
        #expect(l.record("c")?.status == .unresolved(.linkDown, at: at(20)))
    }

    @Test func anAgentThatLeftWhileTheControlWaitedIsUnresolved() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.1))
        l.observe(snapshot([]), now: at(3))
        #expect(l.record("c")?.status == .unresolved(.agentGone, at: at(3)))
    }

    @Test func aFinishedReceiptStaysEightSecondsThenGoes() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "c")
        l.finishDelivery("c", .delivered, now: at(0.1))
        l.observe(snapshot([agent(state: .done)]), now: at(2))
        #expect(l.latest(for: a.id, now: at(2))?.id == "c")
        #expect(l.latest(for: a.id, now: at(2 + ControlLedger.showFinished))?.id == "c")
        #expect(l.latest(for: a.id, now: at(2 + ControlLedger.showFinished + 0.1)) == nil)
        #expect(l.hasRecords(for: a.id))
    }

    @Test func aRefusalIsAFinalReceiptThatSaysWhy() {
        var l = ControlLedger()
        let a = agent(state: .idle)
        let r = l.refuse(.interrupt, agent: a, session: "demo", reason: "This agent is idle, not working: there is nothing to stop.", now: at(0), id: "r")
        #expect(r.status == .refused("This agent is idle, not working: there is nothing to stop.") && !r.isPending && r.finishedAt == at(0))
        #expect(!l.hasPending && l.latest(for: a.id, now: at(3))?.id == "r" && l.latest(for: a.id, now: at(9)) == nil)
    }

    @Test func theNewestControlForAnAgentIsTheOneItsRowShows() {
        var l = ControlLedger()
        let a = agent()
        l.refuse(.interrupt, agent: a, session: "demo", reason: "x", now: at(0), id: "old")
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(1), id: "new")
        #expect(l.latest(for: a.id, now: at(1))?.id == "new" && l.pending(for: a.id)?.id == "new")
        #expect(l.pending(for: .local("w9:p9")) == nil && l.latest(for: .local("w9:p9"), now: at(1)) == nil)
    }

    @Test func aRefusalMadeWhileOneWaitsDoesNotHideTheWaitingReceipt() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "waiting")
        l.refuse(.interrupt, agent: a, session: "demo", reason: "An earlier control for this agent is still waiting for Herdr to report a change.", now: at(1), id: "refused")
        #expect(l.latest(for: a.id, now: at(1))?.id == "waiting" && l.latest(for: a.id, now: at(30))?.id == "waiting")
    }

    @Test func anUnresolvedReceiptComesBackWhenALaterRefusalHasFaded() {
        var l = ControlLedger()
        let a = agent()
        l.begin(.interrupt, agent: a, session: "demo", presses: [.esc], now: at(0), id: "stuck")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("stuck", .delivered, now: at(0.1))
        l.advance(now: at(20))
        l.refuse(.interrupt, agent: a, session: "demo", reason: "x", now: at(30), id: "refused")
        #expect(l.latest(for: a.id, now: at(31))?.id == "refused")                                    // the newer one shows first
        #expect(l.latest(for: a.id, now: at(31 + ControlLedger.showFinished))?.id == "stuck")         // then the unresolved one is still there, undismissed
    }

    @Test func theLedgerKeepsPendingReceiptsWhenItTrims() {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent("w0:p0"), session: "demo", presses: [.esc], now: at(0), id: "pending")
        for i in 0..<(ControlLedger.capacity + 10) { l.refuse(.interrupt, agent: agent("w1:p\(i)"), session: "demo", reason: "x", now: at(1)) }
        #expect(l.records.count <= ControlLedger.capacity + 1)
        #expect(l.record("pending") != nil)
    }

    @Test func aShortTimeoutIsOneSettingOfTheLedger() {
        var l = ControlLedger(timeout: 2)
        l.begin(.interrupt, agent: agent(), session: "demo", presses: [.esc], now: at(0), id: "c")
        #expect(l.record("c")?.deadline == at(2))
    }
}

@Suite("Control receipt: the words") struct ControlReceiptTextTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func line(_ configure: (inout ControlLedger) -> Void, harness: String = "claude", presses: [ControlKey] = [.esc], now: TimeInterval) -> ControlReceiptLine {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent(harness: harness), session: "demo", presses: presses, now: at(0), id: "c")
        configure(&l)
        return ControlReceiptText.line(for: l.record("c")!, now: at(now))
    }

    @Test func submittedSaysStoppingAndWhatIsBeingSent() {
        let x = line({ _ in }, now: 0)
        #expect(x.title == "Stopping\u{2026} sending Esc" && x.tone == .pending && !x.canDismiss && x.isPending)
    }

    @Test func deliveredSaysSentIsNotStoppedAndCountsDown() {
        let x = line({ $0.finishDelivery("c", .delivered, now: at(0.5)) }, now: 3)
        #expect(x.title == "Esc sent. Waiting for the agent to stop." && x.detail == "Herdr reports the change \u{00B7} 17 s left" && x.tone == .pending)
    }

    @Test func resolvedSaysWhatHerdrReported() {
        let x = line({ $0.finishDelivery("c", .delivered, now: at(0.5)); $0.observe(snapshot([agent(state: .idle)]), now: at(2)) }, now: 2)
        #expect(x.title == "Stopped: was working, now idle." && x.tone == .good)
        let q = line({ $0.finishDelivery("c", .delivered, now: at(0.5)); $0.observe(snapshot([agent(state: .blocked)]), now: at(2)) }, now: 2)
        #expect(q.title == "Stopped: was working, now needs you.")
    }

    @Test func unresolvedSaysNotConfirmedAndWhatToDo() {
        let x = line({ $0.finishDelivery("c", .delivered, now: at(0.5)); $0.observe(snapshot([agent()]), now: at(1)); $0.advance(now: at(20)) }, harness: "opencode", presses: [.esc, .esc], now: 21)
        #expect(x.title == "Not confirmed: still working after 20 s.")
        #expect(x.detail == "Esc Esc was delivered. Look at the agent.")
        #expect(x.tone == .caution && x.canDismiss)
        let u = line({ $0.finishDelivery("c", .unknown("no reply within 5 s"), now: at(5)) }, now: 6)
        #expect(u.title == "Not confirmed: Herdr did not confirm the send." && u.detail == "Esc may or may not have arrived. no reply within 5 s")
        let g = line({ $0.finishDelivery("c", .delivered, now: at(0.5)); $0.observe(snapshot([agent()]), now: at(1)); $0.observe(snapshot([]), now: at(2)) }, now: 2)
        #expect(g.title == "Not confirmed: the agent left the session.")
        let d = line({ $0.finishDelivery("c", .delivered, now: at(0.5)); $0.observe(snapshot([agent()]), now: at(1)); $0.advance(now: at(20), down: [.local]) }, now: 20)
        #expect(d.title == "Not confirmed: Herdr was not reachable." && d.detail?.contains("does not know whether Esc worked") == true)
    }

    @Test func failedAndRefusedSayNothingWasSent() {
        let f = line({ $0.finishDelivery("c", .failed("Herdr refused the request (pane_not_found): no such pane"), now: at(1)) }, now: 1)
        #expect(f.title == "Not sent: Herdr refused the request (pane_not_found): no such pane" && f.detail == "Nothing reached the agent." && f.tone == .bad)
        var l = ControlLedger()
        l.refuse(.interrupt, agent: agent(), session: "demo", reason: "Sending to demo is off.", now: at(0), id: "r")
        let r = ControlReceiptText.line(for: l.record("r")!, now: at(0))
        #expect(r.title == "Not sent: Sending to demo is off." && r.tone == .bad && r.canDismiss)
    }
}

@Suite("Control runner: delivering the presses of a plan") struct ControlRunnerTests {
    @Test func everyPressIsItsOwnSendWithTheGapBetweenThem() {
        var sent: [ControlKey] = []
        var pauses: [TimeInterval] = []
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.2, send: { sent.append($0) }, pause: { pauses.append($0) })
        #expect(r == .delivered && sent == [.esc, .esc] && pauses == [0.2])
        var single: [TimeInterval] = []
        _ = ControlRunner.deliver([.ctrlC], gap: 0.2, send: { _ in }, pause: { single.append($0) })
        #expect(single.isEmpty)
    }

    @Test func aRefusalOfTheFirstPressMeansNothingArrived() {
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.2, send: { _ in throw HerdrError.rejected(code: "pane_not_found", message: "no such pane") }, pause: { _ in })
        #expect(r == .failed("Herdr refused the request (pane_not_found): no such pane"))
    }

    @Test func noConfirmedAnswerIsUnknownBecauseTheKeyMayHaveArrived() {
        let r = ControlRunner.deliver([.esc], gap: 0, send: { _ in throw HerdrError.deliveryUnknown("no reply within 5 s") }, pause: { _ in })
        #expect(r == .unknown("no reply within 5 s"))
    }

    @Test func aFailureAfterTheFirstPressLeavesPartOfThePlanInThePaneSoItIsUnknown() {
        var n = 0
        let r = ControlRunner.deliver([.esc, .ctrlU], gap: 0.2, send: { _ in n += 1; if n == 2 { throw HerdrError.rejected(code: "pane_not_found", message: "gone") } }, pause: { _ in })
        guard case .unknown(let why) = r else { Issue.record("must be unknown"); return }
        #expect(why.hasPrefix("1 of 2 keys arrived, then:"))
    }
}

@Suite("Control runner: an armed plan reads the screen between presses (Devin)") struct ArmedRunnerTests {
    let arm = InterruptPlan.Arm.devin

    /// A scripted screen: what each read returns, then the last one for ever. A read can also throw.
    private final class Screen {
        var reads: [String?]
        var count = 0
        init(_ reads: [String?]) { self.reads = reads }
        func read() throws -> String {
            defer { count += 1 }
            guard let r = reads[min(count, reads.count - 1)] else { throw HerdrError.unreachable("no socket") }
            return r
        }
    }

    @Test func theSecondPressGoesOnlyAfterTheScreenShowsTheSignalAndNeverBeforeTheGap() {
        let screen = Screen(["working...", "working...", "working... esc again to interrupt", "idle"])
        var events: [String] = []
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { events.append("read"); return try screen.read() },
                                      send: { events.append("send \($0.label)") }, pause: { events.append("pause \($0)") })
        #expect(r == .delivered)
        // first press, the gap, then reads (with a poll pause between) until the signal, then the second press; the hazard read at the end sees nothing.
        #expect(events == ["send Esc", "pause 0.5", "read", "pause 0.2", "read", "pause 0.2", "read", "send Esc", "pause 0.5", "read"])
    }

    @Test func aScreenThatNeverShowsTheSignalSendsNoSecondPressAndSaysNoRunningTurn() {
        var sent: [ControlKey] = []
        var slept: TimeInterval = 0
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { "an idle composer" }, send: { sent.append($0) }, pause: { slept += $0 })
        #expect(r == .notRunning)
        #expect(sent == [.esc])                                       // one press only: a second on an idle Devin opens its revert picker
        #expect(slept >= 3.5)                                         // the gap, then the whole wait of 3 s
    }

    @Test func aScreenThatCannotBeReadCountsAsNotArmed() {
        var sent: [ControlKey] = []
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { throw HerdrError.unreachable("no socket") }, send: { sent.append($0) }, pause: { _ in })
        #expect(r == .notRunning && sent == [.esc])
        // And an armed plan with no way to read at all presses nothing blind either.
        sent = []
        #expect(ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: nil, send: { sent.append($0) }, pause: { _ in }) == .notRunning && sent == [.esc])
    }

    @Test func aRevertPickerThatAMistimedPressOpenedIsClosedWithOneEscapeNeverEnter() {
        var sent: [ControlKey] = []
        // The picker is on the screen after the first press and goes when a second Escape arrives.
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { sent.count >= 2 ? "idle" : "Revert to step: 3\n\u{21B5} revert" }, send: { sent.append($0) }, pause: { _ in })
        // The screen never shows the signal, so the plan's own second press is not sent; the hazard read finds the picker and one Escape closes it.
        #expect(r == .notRunning)
        #expect(sent == [.esc, .esc])                                 // the first press, and the one that closes the picker
        #expect(!sent.contains(.enter))
    }

    @Test func aPickerThatStaysOpenIsItsOwnReceiptAndWarnsAgainstEnter() {
        var sent: [ControlKey] = []
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { "esc again to interrupt\nRevert to step: 3" }, send: { sent.append($0) }, pause: { _ in })
        #expect(r == .pickerOpen)
        #expect(!sent.contains(.enter))
        var l = ControlLedger()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        l.begin(.interrupt, agent: agent(harness: "devin"), session: "demo", presses: [.esc, .esc], now: t0, id: "p")
        l.finishDelivery("p", r, now: t0.addingTimeInterval(1))
        #expect(l.record("p")?.status == .unresolved(.pickerOpen, at: t0.addingTimeInterval(1)))
        let line = ControlReceiptText.line(for: l.record("p")!, now: t0.addingTimeInterval(2))
        #expect(line.title == "A revert picker may still be open on the agent. Close it with Esc, never Enter." && line.tone == .caution && line.canDismiss)
        #expect(line.detail?.hasPrefix("Enter there reverts file changes.") == true)
        // An Escape that cannot be sent leaves the picker open too.
        var presses = 0
        let failing = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { "esc again to interrupt\nRevert to step: 3" },
                                            send: { _ in presses += 1; if presses >= 3 { throw HerdrError.unreachable("gone") } }, pause: { _ in })   // the two presses go, the Escape that closes the picker does not
        #expect(failing == .pickerOpen && presses == 3)
    }

    @Test func textQuotedHighOnTheScreenIsNotTheSignalOrAPickerOnlyTheLastRowsAreRead() {
        // An agent that prints this very text (editing the README, listing the table) fills the upper screen with it.
        let quoted = (["Revert to step: 3", "\u{21B5} revert", "esc again to interrupt"] + Array(repeating: "output line", count: 30)).joined(separator: "\n")
        var sent: [ControlKey] = []
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { quoted }, send: { sent.append($0) }, pause: { _ in })
        #expect(r == .notRunning)                                     // the quoted signal did not arm the second press
        #expect(sent == [.esc])                                       // and the quoted picker did not make Conn press an Escape to close it
        // The same text in the last rows is the harness's own and counts.
        let real = (Array(repeating: "output line", count: 30) + ["esc again to interrupt"]).joined(separator: "\n")
        var sent2: [ControlKey] = []
        #expect(ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { real }, send: { sent2.append($0) }, pause: { _ in }) == .delivered && sent2 == [.esc, .esc])
        #expect(ControlRunner.bottom("a\n\n  \nb\nc", rows: 2) == "b\nc")
    }

    @Test func aSlowScreenReadDoesNotStretchTheWaitPastItsSeconds() {
        var reads = 0
        var now: TimeInterval = 0
        var shortArm = arm
        shortArm.wait = 1
        shortArm.hazards = []
        // Each read takes 0.6 s of the clock; the pauses are free. By the clock the wait is over after two reads, though only a few of the 0.2 s pauses have been counted.
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: shortArm, screen: { reads += 1; now += 0.6; return "idle" }, send: { _ in }, pause: { _ in }, clock: { now })
        #expect(r == .notRunning)
        #expect(reads == 2)
    }

    @Test func aFailedSendInsideAnArmedPlanIsTheSameAsAnyOther() {
        var n = 0
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.5, arm: arm, screen: { "esc again to interrupt" },
                                      send: { _ in n += 1; if n == 2 { throw HerdrError.rejected(code: "pane_not_found", message: "gone") } }, pause: { _ in })
        guard case .unknown(let why) = r else { Issue.record("expected unknown, got \(r)"); return }
        #expect(why.contains("1 of 2 keys arrived"))
    }

    @Test func aPlanWithoutAnArmIsUntouched() {
        var sent: [ControlKey] = []
        var reads = 0
        let r = ControlRunner.deliver([.esc, .esc], gap: 0.2, screen: { reads += 1; return "" }, send: { sent.append($0) }, pause: { _ in })
        #expect(r == .delivered && sent == [.esc, .esc] && reads == 0)    // no read at all for a blind plan
    }

    @Test func theLedgerEndsANotRunningControlAsUnresolvedAndTheWordsSayWhatHappened() {
        var l = ControlLedger()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        l.begin(.interrupt, agent: agent(harness: "devin"), session: "demo", presses: [.esc, .esc], now: t0, id: "d")
        l.finishDelivery("d", .notRunning, now: t0.addingTimeInterval(4))
        #expect(l.record("d")?.status == .unresolved(.noRunningTurn, at: t0.addingTimeInterval(4)))
        let line = ControlReceiptText.line(for: l.record("d")!, now: t0.addingTimeInterval(5))
        #expect(line.title == "Not confirmed: no running turn showed." && line.tone == .caution && line.canDismiss)
        #expect(line.detail?.contains("Esc reached the agent") == true && line.detail?.contains("pressed nothing more") == true)
        // A later state change never turns it into a result.
        var snap = Snapshot(); snap.agents = [agent(harness: "devin", state: .idle)]
        l.observe(snap, now: t0.addingTimeInterval(10))
        #expect(l.record("d")?.status == .unresolved(.noRunningTurn, at: t0.addingTimeInterval(4)))
    }
}

@Suite("Control receipts across a relaunch") struct ControlRelaunchTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func snapshot(_ agents: [Agent]) -> Snapshot { var s = Snapshot(); s.agents = agents; s.paneIDs = agents.map(\.pane); return s }

    /// A ledger as the last run left it: one waiting control, one unresolved, one resolved, one dismissed, one of another Herdr session.
    private func lastRun() -> ControlLedger {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent("w1:p1", name: "alpha"), session: "demo", presses: [.esc], now: at(0), id: "waiting")
        l.finishDelivery("waiting", .delivered, now: at(1))
        l.begin(.interrupt, agent: agent("w1:p2", name: "beta"), session: "demo", presses: [.esc], now: at(0), id: "unresolved")
        l.finishDelivery("unresolved", .unknown("no reply"), now: at(2))
        l.begin(.interrupt, agent: agent("w1:p3", name: "gamma"), session: "demo", presses: [.esc], now: at(0), id: "resolved")
        l.finishDelivery("resolved", .delivered, now: at(1))
        var s = snapshot([agent("w1:p1", name: "alpha"), agent("w1:p2", name: "beta"), agent("w1:p3", state: .idle, name: "gamma")]); l.observe(s, now: at(3))
        l.begin(.interrupt, agent: agent("w1:p4", name: "delta"), session: "demo", presses: [.esc], now: at(0), id: "dismissed")
        l.finishDelivery("dismissed", .unknown("x"), now: at(2)); l.dismiss("dismissed")
        l.begin(.interrupt, agent: agent("w9:p1", name: "other"), session: "elsewhere", presses: [.esc], now: at(0), id: "elsewhere")
        l.finishDelivery("elsewhere", .unknown("x"), now: at(2))
        s = snapshot([]); _ = s
        return l
    }

    @Test func onlyWhatStillSaysSomethingIsSavedForOneSession() {
        let saved = lastRun().saved(session: "demo")
        #expect(Set(saved.records.map(\.id)) == ["waiting", "unresolved"])          // not the resolved, the dismissed or the other session's
    }

    @Test func aControlThatWasWaitingComesBackUnresolvedNeverAsAResult() {
        let restored = ControlLedger.restored(lastRun().saved(session: "demo"), session: "demo", now: at(100))
        #expect(restored.record("waiting")?.status == .unresolved(.relaunched(delivered: true), at: at(100)))
        #expect(restored.record("unresolved")?.status == .unresolved(.deliveryUnknown("no reply"), at: at(2)))
        #expect(restored.pending(for: .local("w1:p1")) == nil && !restored.hasPending)
        let line = ControlReceiptText.line(for: restored.record("waiting")!, now: at(101))
        #expect(line.title == "Not confirmed: Conn was closed before Herdr answered." && line.tone == .caution && line.canDismiss)
        #expect(line.detail == "Esc was delivered. Look at the agent.")
        // One that was still being sent says the key may or may not have arrived.
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent("w1:p1"), session: "demo", presses: [.esc], now: at(0), id: "sending")
        let r = ControlLedger.restored(l.saved(session: "demo"), session: "demo", now: at(10)).record("sending")!
        #expect(r.status == .unresolved(.relaunched(delivered: false), at: at(10)))
        #expect(ControlReceiptText.line(for: r, now: at(11)).detail == "Esc may or may not have arrived. Look at the agent.")
    }

    @Test func aReceiptDoesNotLandOnADifferentAgentThatHasTheSamePaneIdNameAndHarness() {
        // Herdr's default tab label is a number, so a name like "1" is common: two unlabelled claude agents in w1:p1 are told apart by their session id and folder.
        func a(_ session: String?, _ cwd: String, name: String = "work") -> Agent {
            Agent(pane: "w1:p1", name: name, harness: "claude", state: .working, workspaceID: "w1", tabID: "w1:t1", sessionID: session, cwd: cwd)
        }
        func ledger(saving agent: Agent) -> ControlLedger {
            var l = ControlLedger()
            l.begin(.interrupt, agent: agent, session: "demo", presses: [.esc], now: at(0), id: "x")
            l.finishDelivery("x", .unknown("no reply"), now: at(1))
            return ControlLedger.restored(l.saved(session: "demo"), session: "demo", now: at(50))
        }
        func shown(_ restored: ControlLedger, _ now: Agent) -> Bool {
            var l = restored
            l.observe(snapshot([now]), now: at(51))
            return l.hasRecords(for: .local("w1:p1"))
        }
        let first = a("session-A", "/work/one")
        #expect(shown(ledger(saving: first), a("session-A", "/work/one")))                  // the same agent
        #expect(!shown(ledger(saving: first), a("session-B", "/work/one")))                 // another conversation in that pane
        #expect(!shown(ledger(saving: first), a(nil, "/work/two")))                         // no session id on the new side, another folder
        #expect(shown(ledger(saving: first), a(nil, "/work/one")))                          // nothing contradicts it
        // A bare tab number says nothing about who the agent is: only a session id that matches keeps the receipt.
        let numbered = a("session-A", "/work/one", name: "1")
        #expect(shown(ledger(saving: numbered), a("session-A", "/work/one", name: "1")))
        #expect(!shown(ledger(saving: numbered), a("session-B", "/work/one", name: "1")))
        #expect(!shown(ledger(saving: a(nil, "/work/one", name: "1")), a(nil, "/work/one", name: "1")))
    }

    @Test func aReceiptThatSaidStillWorkingIsNotResolvedLateAfterARelaunchEither() {
        var l = ControlLedger()
        l.begin(.interrupt, agent: agent("w1:p1", name: "alpha"), session: "demo", presses: [.esc], now: at(0), id: "u")
        l.finishDelivery("u", .delivered, now: at(1))
        l.advance(now: at(25))                                                          // 20 s with no change: unresolved, stateUnchanged
        guard case .unresolved(.stateUnchanged, _)? = l.record("u")?.status else { Issue.record("expected stateUnchanged"); return }
        var restored = ControlLedger.restored(l.saved(session: "demo"), session: "demo", now: at(60))     // well inside the 300 s late window
        restored.observe(snapshot([agent("w1:p1", state: .idle, name: "alpha")]), now: at(61))
        guard case .unresolved(.stateUnchanged, _)? = restored.record("u")?.status else { Issue.record("it was resolved late: \(String(describing: restored.record("u")?.status))"); return }
        // The same agent, in the same run, still resolves late as before.
        l.observe(snapshot([agent("w1:p1", state: .idle, name: "alpha")]), now: at(60))
        if case .resolved? = l.record("u")?.status {} else { Issue.record("the in-run late resolution must still work") }
    }

    @Test func aRelaunchedReceiptIsNeverResolvedLateWhateverTheAgentDid() {
        var restored = ControlLedger.restored(lastRun().saved(session: "demo"), session: "demo", now: at(100))
        restored.observe(snapshot([agent("w1:p1", state: .idle, name: "alpha"), agent("w1:p2", state: .working, name: "beta")]), now: at(105))
        #expect(restored.record("waiting")?.status == .unresolved(.relaunched(delivered: true), at: at(100)))
    }

    @Test func aReceiptForAPaneThatIsGoneOrIsAnotherAgentIsHiddenOnceHerdrIsRead() {
        var restored = ControlLedger.restored(lastRun().saved(session: "demo"), session: "demo", now: at(100))
        // Before Herdr is read (an empty snapshot that is not live) nothing is hidden.
        restored.observe(Snapshot.empty, now: at(101), isLive: false)
        #expect(restored.latest(for: .local("w1:p1"), now: at(101)) != nil && restored.latest(for: .local("w1:p2"), now: at(101)) != nil)
        // Pane p1 is still alpha; p2 now holds a different agent.
        restored.observe(snapshot([agent("w1:p1", name: "alpha"), agent("w1:p2", name: "somebody else")]), now: at(102))
        #expect(restored.latest(for: .local("w1:p1"), now: at(102)) != nil)
        #expect(restored.latest(for: .local("w1:p2"), now: at(102)) == nil && !restored.hasRecords(for: .local("w1:p2")))
        // A later snapshot does not check again: the receipt that passed stays.
        restored.observe(snapshot([agent("w1:p1", name: "renamed")]), now: at(103))
        #expect(restored.latest(for: .local("w1:p1"), now: at(103)) != nil)
        // A different harness on the same pane id and name is another agent too.
        var other = ControlLedger.restored(lastRun().saved(session: "demo"), session: "demo", now: at(100))
        other.observe(snapshot([agent("w1:p1", harness: "codex", name: "alpha"), agent("w1:p2", name: "beta")]), now: at(101))
        #expect(!other.hasRecords(for: .local("w1:p1")) && other.hasRecords(for: .local("w1:p2")))
    }

    @Test func aReceiptOlderThanADayDoesNotComeBackAndAnotherSessionsNeverDoes() {
        let saved = lastRun().saved(session: "demo")
        #expect(ControlLedger.restored(saved, session: "demo", now: at(ControlLedger.restoreWindow + 1)).records.isEmpty)
        #expect(ControlLedger.restored(saved, session: "demo", now: at(ControlLedger.restoreWindow - 1)).records.count == 2)
        #expect(ControlLedger.restored(lastRun().saved(session: "elsewhere"), session: "demo", now: at(100)).records.isEmpty)
    }

    @Test func theStoreRoundTripsThroughPreferencesAndIgnoresADamagedValue() throws {
        let suite = "conn.test.receipts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ControlReceiptStore(defaults: defaults, key: "k")
        #expect(store.load(session: "demo", now: at(100)).records.isEmpty)
        store.save(lastRun(), session: "demo")
        let back = store.load(session: "demo", now: at(100))
        #expect(Set(back.records.map(\.id)) == ["waiting", "unresolved"])
        #expect(back.record("unresolved")?.agentName == "beta" && back.record("unresolved")?.harness == "claude" && back.record("unresolved")?.presses == [.esc])
        // Nothing left to say removes the key; a damaged value or another version is ignored.
        store.save(ControlLedger(), session: "demo")
        #expect(defaults.data(forKey: "k.demo") == nil)
        defaults.set(Data("not json".utf8), forKey: "k.demo")
        #expect(store.load(session: "demo", now: at(100)).records.isEmpty)
        defaults.set(Data(#"{"version":2,"records":[]}"#.utf8), forKey: "k.demo")
        #expect(store.load(session: "demo", now: at(100)).records.isEmpty)
    }

    @Test func eachHerdrSessionHasItsOwnValueSoAnotherLaunchNeverWipesIt() throws {
        let suite = "conn.test.receipts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ControlReceiptStore(defaults: defaults, key: "k")
        var elsewhere = ControlLedger()
        elsewhere.begin(.interrupt, agent: agent("w9:p1", name: "other"), session: "elsewhere", presses: [.esc], now: at(0), id: "e")
        elsewhere.finishDelivery("e", .unknown("x"), now: at(1))
        store.save(lastRun(), session: "demo")
        store.save(elsewhere, session: "elsewhere")
        // A launch against `elsewhere` that ends with nothing to keep removes only its own value.
        store.save(ControlLedger(), session: "elsewhere")
        #expect(Set(store.load(session: "demo", now: at(100)).records.map(\.id)) == ["waiting", "unresolved"])
        #expect(store.load(session: "elsewhere", now: at(100)).records.isEmpty)
        store.save(elsewhere, session: "elsewhere")
        #expect(store.load(session: "elsewhere", now: at(100)).records.map(\.id) == ["e"])
    }
}

@Suite("Stop confirmation: the words before a stop") struct StopConfirmationTests {
    @Test func theSentenceAboutDiscardingWorkAndTheKeyItWillPress() {
        let c = StopConfirmation.make(agentName: "builder", harness: "claude")
        #expect(c.title == "Stop builder?" && c.confirmLabel == "Stop")
        #expect(c.message == "Stopping can discard work in progress. Conn will press Esc in this agent's pane. Herdr's own state will say whether it stopped.")
        #expect(StopConfirmation.make(agentName: "g", harness: "grok").message.contains("Conn will press Ctrl+C in this agent's pane."))
        #expect(StopConfirmation.make(agentName: "o", harness: "opencode").message.contains("Conn will press Esc Esc in this agent's pane."))
    }

    @Test func anArmedPlanSaysItReadsTheScreenAndPressesAgainOnlyIfRunning() {
        let m = StopConfirmation.make(agentName: "d", harness: "devin").message
        #expect(m.hasPrefix("Stopping can discard work in progress. "))
        #expect(m.contains("read its screen, and press it again only if the screen shows the agent is running"))
    }

    @Test func theTooltipSaysTheSecondEscapeOfDevinIsConditional() {
        #expect(InterruptTable.plan(forHarness: "claude")?.spoken == "Esc")
        #expect(InterruptTable.plan(forHarness: "opencode")?.spoken == "Esc Esc")
        #expect(InterruptTable.plan(forHarness: "devin")?.spoken == "Esc, then Esc again only if the screen shows a running turn")
    }

    @Test func privacyAndLongNamesAreHandled() {
        #expect(StopConfirmation.make(agentName: "secret project", harness: "claude", privacy: true).title == "Stop this agent?")
        #expect(StopConfirmation.make(agentName: "  ", harness: "claude").title == "Stop this agent?")
        let long = StopConfirmation.make(agentName: String(repeating: "x", count: 100), harness: "claude").title
        #expect(long.count < 70 && long.hasSuffix("\u{2026}?"))
    }

    @Test func aHarnessWithNoKeyGivesTheReasonInstead() {
        let m = StopConfirmation.make(agentName: "p", harness: "polytoken").message
        #expect(m.contains("polytoken has no stop key"))
    }
}

@Suite("Answer keys: the strip for an agent that needs you") struct AnswerKeyRuleTests {
    let on = WritePolicy(writableSessions: ["demo"])
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func theStripIsTheTenKeysOfTheReportAndNotCtrlU() {
        #expect(ControlKey.answerStrip.map(\.herdrName) == ["up", "down", "enter", "esc", "ctrl+c", "1", "2", "3", "y", "n"])
        #expect(!ControlKey.answerStrip.contains(.ctrlU))
        #expect(ControlKey.allCases.filter(\.isNavigation) == [.up, .down])
    }

    @Test func aBlockedAgentOnAnAllowedSessionTakesEveryStripKeyOneAtATime() throws {
        for k in ControlKey.answerStrip {
            let ok = try ControlGate.check(.key(k), agent: agent(state: .blocked), session: "demo", policy: on, pending: nil).get()
            #expect(ok.presses == [k] && ok.gap == 0 && ok.operation == .key(k))
        }
    }

    @Test func aKeyOnlyGoesToAnAgentThatIsWaitingForOne() {
        for s in [AgentState.working, .idle, .done, .unknown] {
            let r = ControlGate.check(.key(.enter), agent: agent(state: s), session: "demo", policy: on, pending: nil)
            #expect(r == .failure(ControlRefusal("This agent is \(s.label), not waiting on you: the answer keys are for an agent that needs you.")))
        }
    }

    @Test func theGateKeepsItsOrderSendingOffFirstThenTheAgentThenTheKey() {
        #expect(ControlGate.check(.key(.enter), agent: agent(state: .blocked), session: "demo", policy: .observeOnly, pending: nil)
                == .failure(ControlRefusal("Sending to demo is off. Turn it on from the status bar to send keys.")))
        #expect(ControlGate.check(.key(.enter), agent: nil, session: "demo", policy: on, pending: nil) == .failure(ControlRefusal("That agent is no longer in the session.")))
        #expect(ControlGate.check(.key(.ctrlU), agent: agent(state: .blocked), session: "demo", policy: on, pending: nil) == .failure(ControlRefusal("Ctrl+U is not one of the answer keys.")))
    }

    @Test func anAnswerWaitsForTheLastOneButAKeyThatOnlyMovesTheSelectionDoesNot() {
        var l = ControlLedger()
        let a = agent(state: .blocked)
        l.begin(.key(.enter), agent: a, session: "demo", presses: [.enter], now: at(0), id: "answer")
        let pending = l.pending(for: a.id)
        for k in [ControlKey.enter, .one, .y, .esc, .ctrlC] {
            #expect(ControlGate.check(.key(k), agent: a, session: "demo", policy: on, pending: pending) == .failure(ControlRefusal("An earlier control for this agent is still waiting for Herdr to report a change.")), "\(k)")
        }
        for k in [ControlKey.up, .down] { #expect((try? ControlGate.check(.key(k), agent: a, session: "demo", policy: on, pending: pending).get()) != nil, "\(k)") }
    }

    @Test func anAnswerResolvesFromHerdrsOwnStateAndTheReceiptSaysWhatItWas() {
        var l = ControlLedger()
        let a = agent(state: .blocked)
        let r = l.begin(.key(.one), agent: a, session: "demo", presses: [.one], now: at(0), id: "c")
        #expect(r.deadline == at(8) && r.stateAtSubmit == .blocked)
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.2))
        #expect(ControlReceiptText.line(for: l.record("c")!, now: at(1)).title == "Key 1 sent. Waiting for the agent to move on.")
        l.observe(snapshot([agent(state: .working)]), now: at(2))
        #expect(l.record("c")?.status == .resolved(.init(from: .blocked, to: .working, at: at(2))))
        #expect(ControlReceiptText.line(for: l.record("c")!, now: at(2)).title == "Answered: was waiting on you, now working.")
    }

    @Test func aKeyThatOnlyMovesTheSelectionIsFinalOnceHerdrHasTakenItAndClaimsNothing() {
        var l = ControlLedger()
        let a = agent(state: .blocked)
        l.begin(.key(.down), agent: a, session: "demo", presses: [.down], now: at(0), id: "n")
        #expect(l.record("n")?.isPending == true && l.record("n")?.operation.progressive == "Sending")
        l.finishDelivery("n", .delivered, now: at(0.1))
        #expect(l.record("n")?.status == .sent(at: at(0.1)) && l.record("n")?.finishedAt == at(0.1) && !l.hasPending && l.pending(for: a.id) == nil)
        let line = ControlReceiptText.line(for: l.record("n")!, now: at(1))
        #expect(line.title == "\u{2193} sent." && line.detail == "It only moves the selection, so Herdr reports no change for it." && !line.canDismiss)
        #expect(l.latest(for: a.id, now: at(1))?.id == "n" && l.latest(for: a.id, now: at(9)) == nil)
        // A later state change is never credited to it.
        l.observe(snapshot([agent(state: .working)]), now: at(2))
        #expect(l.record("n")?.status == .sent(at: at(0.1)))
    }

    @Test func aSelectionKeyThatWasNotTakenIsStillFailedOrUnknownLikeAnyOther() {
        var l = ControlLedger()
        l.begin(.key(.up), agent: agent(state: .blocked), session: "demo", presses: [.up], now: at(0), id: "f")
        l.finishDelivery("f", .failed("Herdr refused the request (pane_not_found): no such pane"), now: at(0.1))
        #expect(l.record("f")?.status == .failed("Herdr refused the request (pane_not_found): no such pane", at: at(0.1)))
        l.begin(.key(.up), agent: agent("w1:p2", state: .blocked), session: "demo", presses: [.up], now: at(1), id: "u")
        l.finishDelivery("u", .unknown("no reply within 5 s"), now: at(6))
        #expect(l.record("u")?.status == .unresolved(.deliveryUnknown("no reply within 5 s"), at: at(6)))
    }

    @Test func anAnswerThatChangesNothingEndsUnresolvedAfterEightSecondsAndSaysItMayBeAskingAgain() {
        var l = ControlLedger()
        let a = agent(state: .blocked)
        l.begin(.key(.enter), agent: a, session: "demo", presses: [.enter], now: at(0), id: "c")
        l.observe(snapshot([a]), now: at(0))
        l.finishDelivery("c", .delivered, now: at(0.2))
        l.advance(now: at(7.9)); #expect(l.record("c")?.isPending == true)
        l.advance(now: at(8))
        #expect(l.record("c")?.status == .unresolved(.stateUnchanged(.blocked), at: at(8)))
        let line = ControlReceiptText.line(for: l.record("c")!, now: at(8))
        #expect(line.title == "Not confirmed: still needs you after 8 s." && line.detail == "Enter was delivered. Look at the agent. It may be asking again." && line.tone == .caution)
        // The strip is free again: nothing is pending for this agent.
        #expect(l.pending(for: a.id) == nil)
    }

    @Test func aStopKeepsItsTwentySecondsAndTheOverrideReplacesBoth() {
        var l = ControlLedger()
        #expect(l.begin(.interrupt, agent: agent(), session: "demo", presses: [.esc], now: at(0)).deadline == at(20))
        #expect(l.begin(.key(.y), agent: agent("w1:p2", state: .blocked), session: "demo", presses: [.y], now: at(0)).deadline == at(8))
        var short = ControlLedger(timeout: 3)
        #expect(short.begin(.key(.y), agent: agent(state: .blocked), session: "demo", presses: [.y], now: at(0)).deadline == at(3))
        #expect(short.begin(.interrupt, agent: agent("w1:p3"), session: "demo", presses: [.esc], now: at(0)).deadline == at(3))
    }
}
