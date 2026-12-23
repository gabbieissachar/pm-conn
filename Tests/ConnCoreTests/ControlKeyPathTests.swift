import Testing
import Foundation
@testable import ConnCore
import FakeHerdrKit

/// The key path end to end against the stand-in Herdr: the write gate, the allow list, `pane.send_keys` as Herdr 0.9.5's API schema shapes it, and a receipt that follows a
/// real stand-in agent from pending to resolved, or to unresolved when the agent ignores the key or Herdr does not answer.
@Suite("Key path against the stand-in Herdr", .serialized) @BlockingTests struct ControlKeyPathTests {
    private func writer(_ endpoint: HerdrEndpoint) -> HerdrClient { HerdrClient(endpoint: endpoint, writePolicy: WritePolicy(writableSessions: [endpoint.session])) }

    private func add(_ endpoint: HerdrEndpoint, _ id: String, state: String = "working", agent: String = "claude", behavior: [String: Any] = [:]) throws {
        let c = HerdrClient(endpoint: endpoint)
        _ = try c.rawCall(method: "fake.add_pane", params: ["pane_id": id, "state": state, "label": "lab \(id)", "agent": agent])
        if !behavior.isEmpty { var p = behavior; p["pane_id"] = id; _ = try c.rawCall(method: "fake.set_key_behavior", params: p) }
    }

    private func sent(_ endpoint: HerdrEndpoint, _ pane: String) throws -> [String] {
        let r = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.dump", params: ["pane_id": pane])
        return ((r["result"] as? [String: Any])?["sent"] as? [String]) ?? []
    }

    @Test func theKeyPathIsAWriteBehindTheSameAllowListAsTheComposeBox() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1")
        let observer = HerdrClient(endpoint: endpoint)
        #expect(throws: HerdrError.writeRefused(session: "fake1", method: "pane.send_keys")) { try observer.sendKey(pane: "w90:p1", key: .esc) }
        let other = HerdrClient(endpoint: endpoint, writePolicy: WritePolicy(writableSessions: ["somewhere-else"]))
        #expect(throws: HerdrError.self) { try other.sendKey(pane: "w90:p1", key: .esc) }
        #expect(try sent(endpoint, "w90:p1").isEmpty)                         // nothing reached the stand-in
        try writer(endpoint).sendKey(pane: "w90:p1", key: .esc)
        #expect(try sent(endpoint, "w90:p1") == ["<esc>"])
    }

    @Test func aKeyOffTheAllowListNeverBecomesARequest() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", behavior: ["behavior": "ignores"])
        let w = writer(endpoint)
        for bad in [["ctrl+d"], ["nonsense"], ["escape"], ["esc", "esc"], [], ["Esc"], ["f1"], ["ctrl+c; rm -rf /"]] {
            #expect(throws: HerdrError.self, "\(bad)") { _ = try w.call(.sendKeys(pane: "w90:p1", keys: bad)) }
        }
        do { _ = try w.call(.sendKeys(pane: "w90:p1", keys: ["ctrl+d"])) } catch let e as HerdrError {
            guard case .keyRefused(let why) = e else { Issue.record("expected keyRefused, got \(e)"); return }
            #expect(why.contains("\"ctrl+d\" is not one Conn sends"))
        }
        #expect(throws: HerdrError.invalidArgument("pane id")) { try w.sendKey(pane: "w1:p1; rm", key: .esc) }
        #expect(try sent(endpoint, "w90:p1").isEmpty)
    }

    @Test func herdrValidatesEveryKeyBeforeWritingAnyOfThem() throws {
        // The stand-in does what Herdr does (docs: it validates every key before it writes any bytes): one bad name in a request and nothing arrives.
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1")
        let c = HerdrClient(endpoint: endpoint)
        let bad = try c.rawCall(method: "pane.send_keys", params: ["pane_id": "w90:p1", "keys": ["esc", "nonsense"]])
        #expect((bad["error"] as? [String: Any])?["code"] as? String == "invalid_key")
        #expect(try sent(endpoint, "w90:p1").isEmpty)
        let ok = try c.rawCall(method: "pane.send_keys", params: ["pane_id": "w90:p1", "keys": ["up", "ENTER", "ctrl+c", "1"]])
        #expect((ok["result"] as? [String: Any])?["type"] as? String == "ok")
        #expect(try sent(endpoint, "w90:p1") == ["<up>", "<enter>", "<ctrl+c>", "<1>"])
        let gone = try c.rawCall(method: "pane.send_keys", params: ["pane_id": "w99:p9", "keys": ["esc"]])
        #expect((gone["error"] as? [String: Any])?["code"] as? String == "pane_not_found")
    }

    /// Runs a control the way the app does: gate, receipt, request off the main thread, then Herdr's own state through the store until the ledger settles.
    private func run(_ endpoint: HerdrEndpoint, pane: String, ledger: inout ControlLedger, store: HerdrStore, client: HerdrClient, waitFor: TimeInterval = testPatience) throws -> ControlRecord {
        let agent = try #require(store.snapshot.agent(pane))
        let approved = try ControlGate.check(.interrupt, agent: agent, session: endpoint.session, policy: client.writePolicy, pending: ledger.pending(for: .local(pane))).get()
        let rec = ledger.begin(.interrupt, agent: agent, session: endpoint.session, presses: approved.presses, now: Date())
        let delivery = ControlRunner.deliver(approved.presses, gap: approved.gap, arm: approved.arm,
                                             screen: approved.arm == nil ? nil : { try client.readPane(pane, source: .visible, ansi: false) },
                                             send: { try client.sendKey(pane: pane, key: $0) })
        ledger.finishDelivery(rec.id, delivery, now: Date())
        let end = Date().addingTimeInterval(waitFor)
        while ledger.record(rec.id)?.isPending == true, Date() < end {
            let next = Date().addingTimeInterval(0.05)
            RunLoop.current.run(until: next)
            Thread.sleep(until: next)   // as in `waitUntil`: no spinning
            ledger.observe(store.snapshot, now: Date())
            ledger.advance(now: Date(), down: store.link == .live ? [] : [.local])
        }
        return try #require(ledger.record(rec.id))
    }

    @Test func aStopKeyStopsAStandInAgentAndTheReceiptGoesFromPendingToResolved() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", behavior: ["delay": 0.4])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .working })
        var ledger = ControlLedger(timeout: testPatience)             // resolved by Herdr's report of the change, not by the clock: a clock of seconds is a race on a loaded machine
        let started = Date()
        let r = try run(endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        guard case .resolved(let o) = r.status else { Issue.record("expected resolved, got \(r.status)"); return }
        #expect(o.from == .working && o.to == .idle)
        #expect(o.at.timeIntervalSince(started) >= 0.35)                      // it stayed pending until Herdr reported the change, not at delivery
        #expect(try sent(endpoint, "w90:p1") == ["<esc>"])
    }

    @Test func devinIsStoppedByASecondEscapeOnlyAfterItsScreenShowsTheSignal() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", agent: "devin", behavior: ["devin": true, "delay": 0.3])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .working })
        var ledger = ControlLedger(timeout: testPatience)
        let r = try run(endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        guard case .resolved(let o) = r.status else { Issue.record("expected resolved, got \(r.status)"); return }
        #expect(o.from == .working && o.to == .idle)
        #expect(try sent(endpoint, "w90:p1") == ["<esc>", "<esc>"])             // the second press went after the screen showed "esc again to interrupt"
        let d = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.dump", params: ["pane_id": "w90:p1"])
        #expect((d["result"] as? [String: Any])?["revert_picker"] as? Bool == false && (d["result"] as? [String: Any])?["reverted"] as? Bool == false)
    }

    @Test func anIdleDevinGetsOneEscapeAndNoPickerOpensWhereABlindDoublePressWouldOpenIt() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", state: "idle", agent: "devin", behavior: ["devin": true])
        try add(endpoint, "w90:p2", state: "idle", agent: "devin", behavior: ["devin": true])
        let w = writer(endpoint)
        let dump = { (pane: String) throws -> [String: Any] in (try HerdrClient(endpoint: endpoint).rawCall(method: "fake.dump", params: ["pane_id": pane])["result"] as? [String: Any]) ?? [:] }
        // The hazard the plan guards against, shown on the stand-in: two Escapes close together open the revert picker.
        try w.sendKey(pane: "w90:p2", key: .esc); try w.sendKey(pane: "w90:p2", key: .esc)
        #expect(try dump("w90:p2")["revert_picker"] as? Bool == true)
        // The armed plan, run on an idle Devin (the gate would not even offer it): one Escape, no signal, nothing more.
        let plan = try #require(InterruptTable.plan(forHarness: "devin"))
        var quick = plan.arm!; quick.wait = 0.3
        let r = ControlRunner.deliver(plan.presses, gap: plan.gap, arm: quick, screen: { try w.readPane("w90:p1", source: .visible, ansi: false) }, send: { try w.sendKey(pane: "w90:p1", key: $0) })
        #expect(r == .notRunning)
        #expect(try sent(endpoint, "w90:p1") == ["<esc>"])
        #expect(try dump("w90:p1")["revert_picker"] as? Bool == false)
    }

    @Test func aRevertPickerFoundOpenIsClosedWithEscapeAndEnterIsNeverSent() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", state: "idle", agent: "devin", behavior: ["devin": true])
        let w = writer(endpoint)
        try w.sendKey(pane: "w90:p1", key: .esc); try w.sendKey(pane: "w90:p1", key: .esc)          // a mistimed pair opened it
        let before = try sent(endpoint, "w90:p1")
        let plan = try #require(InterruptTable.plan(forHarness: "devin"))
        var quick = plan.arm!; quick.wait = 0.2
        _ = ControlRunner.deliver(plan.presses, gap: 0.05, arm: quick, screen: { try w.readPane("w90:p1", source: .visible, ansi: false) }, send: { try w.sendKey(pane: "w90:p1", key: $0) })
        let d = (try HerdrClient(endpoint: endpoint).rawCall(method: "fake.dump", params: ["pane_id": "w90:p1"])["result"] as? [String: Any]) ?? [:]
        #expect(d["revert_picker"] as? Bool == false && d["reverted"] as? Bool == false)
        #expect(!(try sent(endpoint, "w90:p1")).contains("<enter>"))
        #expect(try sent(endpoint, "w90:p1").count > before.count)
    }

    @Test func anAgentThatIgnoresTheKeyEndsUnresolvedWhenTheTimeoutPasses() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", behavior: ["behavior": "ignores"])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .working })
        var ledger = ControlLedger(timeout: 1.5)
        let r = try run(endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        #expect(r.status == .unresolved(.stateUnchanged(.working), at: r.finishedAt ?? Date()))
        #expect(try sent(endpoint, "w90:p1") == ["<esc>"])                    // it was delivered: that is what makes it unresolved and not failed
    }

    @Test func aServerThatDoesNotAnswerTheSendLeavesTheControlUnresolvedBecauseTheKeyMayHaveArrived() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1")
        let c = writer(endpoint)
        c.timeout = 0.4
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.stall", params: ["on": true])
        defer { _ = try? HerdrClient(endpoint: endpoint).rawCall(method: "fake.stall", params: ["on": false]) }
        do { try c.sendKey(pane: "w90:p1", key: .esc) } catch let e as HerdrError {
            guard case .deliveryUnknown(let why) = e else { Issue.record("expected deliveryUnknown, got \(e)"); return }
            #expect(why.hasPrefix("no reply within"))
            let delivery = ControlRunner.deliver([.esc], gap: 0, send: { _ in throw e })
            #expect(delivery == .unknown(why))
        }
    }

    @Test func theKeyAHarnessNeedsIsTheOneThatStopsItGrokOnCtrlCOpenCodeOnADoubleEscape() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", agent: "grok", behavior: ["delay": 0.2, "stop_key": "ctrl+c"])
        try add(endpoint, "w91:p1", agent: "opencode", behavior: ["delay": 0.2, "presses": 2])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.harness == "grok" && store.snapshot.agent("w91:p1")?.harness == "opencode" })
        var ledger = ControlLedger(timeout: testPatience)
        let g = try run(endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        let o = try run(endpoint, pane: "w91:p1", ledger: &ledger, store: store, client: writer(endpoint))
        for r in [g, o] { if case .resolved = r.status {} else { Issue.record("expected resolved, got \(r.status)") } }
        #expect(try sent(endpoint, "w90:p1") == ["<ctrl+c>"])
        #expect(try sent(endpoint, "w91:p1") == ["<esc>", "<esc>"])
    }

    /// The same, for one key of the answer strip.
    private func runKey(_ key: ControlKey, _ endpoint: HerdrEndpoint, pane: String, ledger: inout ControlLedger, store: HerdrStore, client: HerdrClient, waitFor: TimeInterval = testPatience) throws -> ControlRecord {
        let agent = try #require(store.snapshot.agent(pane))
        let approved = try ControlGate.check(.key(key), agent: agent, session: endpoint.session, policy: client.writePolicy, pending: ledger.pending(for: .local(pane))).get()
        let rec = ledger.begin(approved.operation, agent: agent, session: endpoint.session, presses: approved.presses, now: Date())
        let delivery = ControlRunner.deliver(approved.presses, gap: approved.gap, send: { try client.sendKey(pane: pane, key: $0) })
        ledger.finishDelivery(rec.id, delivery, now: Date())
        let end = Date().addingTimeInterval(waitFor)
        while ledger.record(rec.id)?.isPending == true, Date() < end {
            let next = Date().addingTimeInterval(0.05)
            RunLoop.current.run(until: next)
            Thread.sleep(until: next)   // as in `waitUntil`: no spinning
            ledger.observe(store.snapshot, now: Date())
            ledger.advance(now: Date(), down: store.link == .live ? [] : [.local])
        }
        return try #require(ledger.record(rec.id))
    }

    @Test func anAnswerKeyMovesABlockedStandInAgentOnAndTheReceiptResolvesFromItsState() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", state: "blocked", behavior: ["delay": 0.3])
        try add(endpoint, "w90:p2", state: "blocked", behavior: ["delay": 0.3])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .blocked && store.snapshot.agent("w90:p2")?.state == .blocked })
        var ledger = ControlLedger(timeout: testPatience)       // an answer's own 8 s is tight on a machine busy with other builds; the timeout itself is tested in the ledger suite
        let yes = try runKey(.one, endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        guard case .resolved(let o) = yes.status else { Issue.record("expected resolved, got \(yes.status)"); return }
        #expect(o.from == .blocked && o.to == .working)
        let no = try runKey(.esc, endpoint, pane: "w90:p2", ledger: &ledger, store: store, client: writer(endpoint))
        guard case .resolved(let c) = no.status else { Issue.record("expected resolved, got \(no.status)"); return }
        #expect(c.from == .blocked && c.to == .idle)
        #expect(try sent(endpoint, "w90:p1") == ["<1>"] && sent(endpoint, "w90:p2") == ["<esc>"])
    }

    @Test func aKeyThatMovesTheSelectionIsSentAndLeavesTheAgentBlocked() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", state: "blocked")
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .blocked })
        var ledger = ControlLedger()
        let r = try runKey(.down, endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        guard case .sent = r.status else { Issue.record("expected sent, got \(r.status)"); return }
        #expect(try sent(endpoint, "w90:p1") == ["<down>"])
        Thread.sleep(forTimeInterval: 0.6)
        #expect(store.snapshot.agent("w90:p1")?.state == .blocked)
        // And the next answer is not held up by it.
        #expect(ledger.pending(for: .local("w90:p1")) == nil)
    }

    @Test func anAnswerTheAgentIgnoresEndsUnresolvedAndFreesTheStrip() throws {
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", state: "blocked", behavior: ["behavior": "ignores"])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .blocked })
        var ledger = ControlLedger(timeout: 1.5)
        let r = try runKey(.enter, endpoint, pane: "w90:p1", ledger: &ledger, store: store, client: writer(endpoint))
        #expect(r.status == .unresolved(.stateUnchanged(.blocked), at: r.finishedAt ?? Date()))
        #expect(try sent(endpoint, "w90:p1") == ["<enter>"] && ledger.pending(for: .local("w90:p1")) == nil)
    }

    @Test func anAgentIsNotStoppedByTheWrongKey() throws {
        // The stand-in is strict the way the harnesses are: grok ignores Escape (it only moves focus), so a wrong key is a control that stays unresolved.
        let (server, endpoint) = try makeServer(agents: 1)
        defer { server.stop() }
        try add(endpoint, "w90:p1", agent: "grok", behavior: ["delay": 0.2, "stop_key": "ctrl+c"])
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agent("w90:p1")?.state == .working })
        try writer(endpoint).sendKey(pane: "w90:p1", key: .esc)
        #expect(try sent(endpoint, "w90:p1") == ["<esc>"])
        Thread.sleep(forTimeInterval: 1.0)                                    // well past the stand-in's 0.2 s: the state would have moved by now
        #expect(store.snapshot.agent("w90:p1")?.state == .working)
    }
}
