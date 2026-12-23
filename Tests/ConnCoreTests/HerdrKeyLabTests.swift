import Testing
import Foundation
@testable import ConnCore

/// The lab-only end-to-end check of the key path (README "Stopping an agent", ROADMAP N6): the real client, the real gate, the real ledger, against REAL Herdr panes in a throwaway
/// lab session, never against a person's own session.
///
/// Skipped unless `CONN_HERDR_LAB_KEYS_SESSION` names a session called `fm-lab-...` (any other name is refused), and `CONN_HERDR_LAB_KEYS_PANES` lists its lab agents as
/// `name=pane,name=pane` (`stops`, `ignores`, `blocked`, `grok`, `devin`). `tools/herdr-key-lab/run-lab.sh` makes all of it: it provisions the session through the firstmate lab
/// helper, starts a stand-in agent (`tools/herdr-key-lab/lab-agent.py`, not a real agent) in each pane, runs this suite and tears the session down. Run by hand:
/// `HERDR_LAB_HELPER=/path/to/fm-herdr-lab.sh tools/herdr-key-lab/run-lab.sh`.
///
/// What it settles that the stand-in Herdr cannot: that `pane.send_keys` takes `{pane_id, keys}` as the bundled schema says, what error code Herdr gives a bad key name, that a key
/// reaches a real pane's terminal, what `agent` label Herdr gives an agent that reports itself as claude or grok, and that Herdr's own `agent_status` moves (or does not) so a
/// receipt goes pending, then resolved or unresolved. It prints a `lab:` line for each fact, so the run is its own record.
enum HerdrKeyLab {
    static var requested: Bool { ProcessInfo.processInfo.environment["CONN_HERDR_LAB_KEYS_SESSION"] != nil }
    static var session: String? {
        guard let s = ProcessInfo.processInfo.environment["CONN_HERDR_LAB_KEYS_SESSION"],
              s.range(of: "^fm-lab-[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { return nil }
        return s
    }
    static var panes: [String: String] {
        var out: [String: String] = [:]
        for part in (ProcessInfo.processInfo.environment["CONN_HERDR_LAB_KEYS_PANES"] ?? "").split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, HerdrEndpoint.validPaneID(kv[1]) { out[kv[0]] = kv[1] }
        }
        return out
    }
}

@Suite("Key path against a real Herdr lab session", .enabled(if: HerdrKeyLab.requested), .serialized) @BlockingTests struct HerdrKeyLabTests {
    private func settle(_ store: HerdrStore, _ pane: String, _ state: AgentState, timeout: TimeInterval = 20) -> Bool {
        waitUntil(timeout) { store.snapshot.agent(pane)?.state == state }
    }

    /// The gate, the keys, the ledger and the client, exactly as the app composes them.
    private func control(_ operation: ControlOperation, pane: String, ledger: inout ControlLedger, store: HerdrStore, client: HerdrClient, session: String, waitFor: TimeInterval = 30) throws -> ControlRecord {
        let agent = try #require(store.snapshot.agent(pane), "the lab agent \(pane) is in the snapshot")
        let approved = try ControlGate.check(operation, agent: agent, session: session, policy: client.writePolicy, pending: ledger.pending(for: .local(pane))).get()
        let rec = ledger.begin(approved.operation, agent: agent, session: session, presses: approved.presses, now: Date())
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

    @Test func realPanesTakeTheKeysAndTheReceiptFollowsHerdrsOwnState() throws {
        let lab = try #require(HerdrKeyLab.session, "CONN_HERDR_LAB_KEYS_SESSION must name a session called fm-lab-...")
        let panes = HerdrKeyLab.panes
        let endpoint = HerdrEndpoint(session: lab)
        #expect(!endpoint.isStandIn || ProcessInfo.processInfo.environment["CONN_HERDR_SOCKET_DIR"] != nil)
        let client = HerdrClient(endpoint: endpoint, writePolicy: WritePolicy(writableSessions: [lab]))
        let observer = HerdrClient(endpoint: endpoint)
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live }, "the lab session answers")
        let snap = try observer.snapshot()
        print("lab: herdr \(snap.herdrVersion ?? "?") protocol \(snap.protocolVersion.map(String.init) ?? "?"), \(snap.agents.count) agents: \(snap.agents.map { "\($0.id)=\($0.harness)/\($0.state.label)" })")
        var ledger = ControlLedger()

        // A refused key never becomes a request, and a bad name that Herdr itself sees is refused as a whole.
        let stops = try #require(panes["stops"], "a `stops` pane")
        #expect(throws: HerdrError.self) { _ = try client.call(.sendKeys(pane: stops, keys: ["ctrl+d"])) }
        let raw = try observer.rawCall(method: "pane.send_keys", params: ["pane_id": stops, "keys": ["esc", "nonsense"]])
        print("lab: pane.send_keys with a bad key name answers \((raw["error"] as? [String: Any]).map { "\($0["code"] ?? "?"): \($0["message"] ?? "")" } ?? "no error: \(raw)")")
        #expect(raw["error"] != nil, "Herdr refuses a request with a bad key name")

        // A key that stops an agent: pending, then resolved from Herdr's own state.
        #expect(settle(store, stops, .working), "the `stops` lab agent reports working")
        print("lab: the stops agent is labelled \(store.snapshot.agent(stops)?.harness ?? "-"); the table says \(InterruptTable.plan(forHarness: store.snapshot.agent(stops)?.harness ?? "")?.label ?? "NO PLAN")")
        let started = Date()
        let r = try control(.interrupt, pane: stops, ledger: &ledger, store: store, client: client, session: lab)
        print("lab: stop on `stops` -> \(r.status) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        if case .resolved(let o) = r.status { #expect(o.from == .working && o.to != .working) } else { Issue.record("expected resolved, got \(r.status)") }

        // An agent that ignores the key: unresolved, not failed.
        if let ignores = panes["ignores"] {
            #expect(settle(store, ignores, .working))
            ledger.timeout = 4
            let u = try control(.interrupt, pane: ignores, ledger: &ledger, store: store, client: client, session: lab)
            ledger.timeout = nil
            print("lab: stop on `ignores` -> \(u.status)")
            if case .unresolved(.stateUnchanged(.working), _) = u.status {} else { Issue.record("expected unresolved, got \(u.status)") }
        }

        // A blocked agent answered through the strip, and a selection key that only moves the selection.
        if let blocked = panes["blocked"] {
            #expect(settle(store, blocked, .blocked), "the `blocked` lab agent reports blocked")
            let d = try control(.key(.down), pane: blocked, ledger: &ledger, store: store, client: client, session: lab)
            print("lab: down on `blocked` -> \(d.status)")
            if case .sent = d.status {} else { Issue.record("expected sent, got \(d.status)") }
            let a = try control(.key(.one), pane: blocked, ledger: &ledger, store: store, client: client, session: lab)
            print("lab: key 1 on `blocked` -> \(a.status)")
            if case .resolved(let o) = a.status { #expect(o.from == .blocked) } else { Issue.record("expected resolved, got \(a.status)") }
        }

        // Devin: an armed plan. The first Escape draws the signal on the real pane, the runner reads it with `pane.read` and sends the second, and the receipt resolves from Herdr's state.
        // Afterwards the agent is idle: the same plan on it presses once, sees no signal and presses nothing more (two close Escapes would open its revert picker).
        if let devin = panes["devin"] {
            #expect(settle(store, devin, .working), "the `devin` lab agent reports working")
            print("lab: the devin agent is labelled \(store.snapshot.agent(devin)?.harness ?? "-"); the table says \(InterruptTable.plan(forHarness: store.snapshot.agent(devin)?.harness ?? "")?.label ?? "NO PLAN")")
            let started = Date()
            let v = try control(.interrupt, pane: devin, ledger: &ledger, store: store, client: client, session: lab)
            print("lab: stop on `devin` -> \(v.status) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            if case .resolved(let o) = v.status { #expect(o.from == .working && o.to != .working) } else { Issue.record("expected resolved, got \(v.status)") }
            let screen = try observer.readPane(devin, source: .visible, ansi: false)
            print("lab: the devin pane shows \(screen.contains("Interrupted") ? "Interrupted" : "no Interrupted line"); signal still on screen: \(screen.contains("esc again to interrupt"))")
            #expect(screen.contains("Interrupted"))
            // The same plan on the now idle agent, run past the gate on purpose (the gate would refuse an idle agent): one press, then no signal.
            let plan = try #require(InterruptTable.plan(forHarness: "devin"))
            var quick = plan.arm!; quick.wait = 1
            let idle = ControlRunner.deliver(plan.presses, gap: plan.gap, arm: quick, screen: { try client.readPane(devin, source: .visible, ansi: false) }, send: { try client.sendKey(pane: devin, key: $0) })
            let after = try observer.readPane(devin, source: .visible, ansi: false)
            print("lab: the armed plan on an idle devin -> \(idle); revert picker shown: \(after.contains("Revert to step:")); REVERTED printed: \(after.contains("REVERTED"))")
            #expect(idle == .notRunning)
            #expect(!after.contains("Revert to step:") && !after.contains("REVERTED"))
        }

        // The harness decides the key: a lab agent that reports itself as grok is stopped by Ctrl+C.
        if let grok = panes["grok"] {
            #expect(settle(store, grok, .working))
            print("lab: the grok agent is labelled \(store.snapshot.agent(grok)?.harness ?? "-")")
            let g = try control(.interrupt, pane: grok, ledger: &ledger, store: store, client: client, session: lab)
            print("lab: stop on `grok` -> \(g.status)")
            if case .resolved = g.status {} else { Issue.record("expected resolved, got \(g.status)") }
        }
    }
}
