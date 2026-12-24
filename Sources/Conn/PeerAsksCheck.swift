// `--ui-check` steps for the asks of other machines (multi-machine slice H5; README "Machines" and "Open asks"), on stand-ins only: no ssh, no node, no real Herdr.
//
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=peer-asks ./run.sh --fixture --fixture-machines 2 --ui-check
//
// `run.sh` serves the second machine (`fake-m2`) beside the first (`fake`); both hold the pane ids `w01:p1` and `w01:p2`, and it copies the made-up `peer-asks.json` (Resources/fixture) to a scratch
// file the check may rewrite. The file holds one ask for mac2's `w01:p1` and three that must join no row: one that names this Mac's session under mac2's id, one for a machine that is not in the
// fleet, and one that uses this Mac's own id. What it proves: the far ask is on the far agent's row and in the count and no local row or read mark is touched; a click on that row opens no
// conversation of this Mac's reader and the notice names the machine; Watch does not offer the agent a column and its header, when a column holds it, shows the machine (all with no list from the
// reader of that machine's conversations: `far-sessions` covers a list that has them); a file that stops
// being the peer feed takes the far asks away and leaves the local ones.
//
// Name it without `fleet`: the fleet check ends by stopping mac2's stand-in (its own steps), so a check that runs after it finds mac2 down. It is not part of the plain full `--ui-check` (that launch has one machine and says SKIP);
// `asks` is not for a two-machine launch either (it counts this Mac's eight asks, and a far ask is a ninth).
import SwiftUI
import ConnCore

@MainActor
enum PeerAsksCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.machines.count > 1, let second = model.machines.dropFirst().first, second.kind == .standIn else {
            print("ui-check: SKIP the asks of other machines (needs a launch with --fixture --fixture-machines 2)"); return
        }
        let first = model.primaryMachine, store = model.openAsks
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func ref(_ m: Machine, _ pane: String) -> AgentRef { AgentRef(machine: m.id, pane: pane) }
        let far = ref(second, "w01:p1"), near = ref(first, "w01:p1")
        let b = second.id.rawValue
        let saved = (mode: model.mode, web: model.showWeb, tab: model.webTab, watch: model.watchOn, follows: model.readerFollows)
        defer { model.watchOn = saved.watch; model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.readerFollows = saved.follows; store.clearRead() }
        store.clearRead(); store.showRead = false
        model.mode = .agent; model.showWeb = true; model.webTab = .reader; model.readerFollows = true

        let up = await until { model.fleet.takingPart.count == 2 && model.fleet.member(second.id)?.snapshot.agents.count == 4 }
        _ = FleetCheck.call(second, "fake.set_state", ["pane_id": "w01:p1", "state": "idle"])
        _ = FleetCheck.call(first, "fake.set_state", ["pane_id": "w01:p1", "state": "idle"])
        let joined = await until { store.asks.byAgent[far] != nil }
        report("both machines are up and the peer file is read for the fleet's second machine", up && joined, "up=\(up) machines=\(model.machines.map(\.id.rawValue)) sessions=\(model.peerAskSessions)")

        // 1. The join: (machine, Herdr session, pane).
        let farAsks = store.asks.byAgent.filter { $0.key.machine == second.id }
        report("the other machine's ask is on that machine's agent, and only the ask of its own session joined (the three others are left out)",
               joined && farAsks.count == 1 && farAsks[far]?.session.hasSuffix("a1") == true && !store.asks.byAgent.values.contains { ["a2", "a3", "a4"].contains(String($0.session.suffix(2))) },
               "far=\(farAsks.keys.map(\.description)) all=\(store.asks.byAgent.keys.map(\.description).sorted())")
        report("this Mac's row with the same pane id has no ask, and this Mac's own ask on another pane is still there",
               store.asks.byAgent[near] == nil && store.asks.byAgent[ref(first, "w01:p2")] != nil && store.asks.byAgent[ref(second, "w01:p2")] == nil,
               "near=\(store.asks.byAgent[near] != nil) mac/p2=\(store.asks.byAgent[ref(first, "w01:p2")] != nil) \(b)/p2=\(store.asks.byAgent[ref(second, "w01:p2")] != nil)")
        let farAgent = model.fleet.agent(far)
        report("the row shows the ask's text", farAgent.flatMap { model.ask(for: $0) }?.text.hasPrefix("Should the far copy keep the old retry count?") == true, "text=\(farAgent.flatMap { model.ask(for: $0) }?.text ?? "-")")

        // 2. The count, and the read mark by machine.
        let before = model.needYouCount
        guard let farAsk = store.asks.byAgent[far] else { return }
        store.markRead(farAsk)
        let marks = store.read.marked.keys
        report("marking the far ask read takes one from the count, and the mark carries the machine so no local ask is read by it",
               model.needYouCount == before - 1 && marks.count == 1 && marks.allSatisfy { $0.hasPrefix(b + "\u{1F}") } && store.asks.byAgent.filter({ !($0.key.machine == second.id) }).values.allSatisfy { !store.isRead($0) },
               "before=\(before) after=\(model.needYouCount) marks=\(marks.map { $0.replacingOccurrences(of: "\u{1F}", with: "|") })")
        store.markUnread(farAsk)
        report("marking it unread puts it back in the count", model.needYouCount == before && store.read.isEmpty, "count=\(model.needYouCount)")

        // 3. A click on the row: nothing of this Mac's reader opens, the notice names the machine, the ask stays unread.
        model.sidebarOpenAgent(farAgent!); await wait(0.6)
        report("a click on the far agent's row selects it and opens no conversation: the notice reads \"No transcript from \(b) here yet\"",
               model.selectedRef == far && model.readerSession(for: farAgent!) == nil && model.noTranscriptMachine == b && model.readerHasNoTranscript,
               "selected=\(model.selectedRef?.description ?? "-") session=\(model.readerSession(for: farAgent!) ?? "-") notice=\(model.noTranscriptMachine ?? "-")")
        report("the ask stays unread: nothing was opened for it", !store.isRead(farAsk) && model.ask(for: farAgent!) != nil, "read=\(store.isRead(farAsk))")
        if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] {
            if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }
            await wait(0.5)
            await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent("peer-asks-notice.png"), webSnapshots: false)
        }
        report("a Watch column takes no asking reply from a far ask while the reader's list does not hold its conversation", model.watch.openAskTurnID(farAsk.session) == nil, "turn=\(model.watch.openAskTurnID(farAsk.session) ?? "-")")
        model.select(near); await wait(0.4)
        report("an agent of the first machine has no such notice", model.noTranscriptMachine == nil, "notice=\(model.noTranscriptMachine ?? "-")")

        // 4. Watch: no column for the far agent, a chip when a column holds it.
        let uniq = "00000000-0000-4000-8000-0000000000b2"
        _ = FleetCheck.call(second, "fake.set_session", ["pane_id": "w01:p1", "session": uniq])
        _ = await until { model.fleet.agent(far)?.sessionID == uniq }
        report("Watch does not offer the far agent a column (neither the session Herdr names nor the one its ask names)",
               !model.watchCandidates().contains(uniq) && !model.watchCandidates().contains { $0.hasSuffix("0a1") },
               "candidates=\(model.watchCandidates().count)")
        model.watchOn = true
        await wait(1.0)
        _ = model.watch.apply(WatchSetup(columns: [uniq]))
        await wait(1.5)
        let held = model.agent(forSession: uniq)
        report("a Watch column that holds the far agent's conversation has the machine for its chip, and an agent of the first machine has none",
               held?.id == far && model.machineSuffix(for: held!) == b && model.fleet.agent(near).flatMap { model.machineSuffix(for: $0) } == nil,
               "agent=\(held?.id.description ?? "-") suffix=\(held.flatMap { model.machineSuffix(for: $0) } ?? "-") farSession=\(model.fleet.agent(far)?.sessionID ?? "-") link=\(second.link) takingPart=\(model.fleet.takingPart.map(\.id.rawValue))")
        if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] {
            await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent("peer-asks-watch-chip.png"), webSnapshots: false)
        }
        model.watchOn = false
        _ = FleetCheck.call(second, "fake.set_session", ["pane_id": "w01:p1", "session": "00000000-0000-4000-8000-000000000000"])

        // 5. A file that stops being the peer feed takes the far asks away and leaves the local ones; the real one brings them back.
        // Only the scratch copy `run.sh` made (a file in its /tmp/conn-fixture-* folder) is ever rewritten: never the bundle's file, and never a node's real one a variable might name.
        guard let path = ProcessInfo.processInfo.environment["CONN_PEER_ASKS_FILE"], path.hasPrefix("/tmp/conn-fixture-") || path.hasPrefix("/private/tmp/conn-fixture-"),
              let original = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            print("ui-check: info the peer file is not the scratch copy run.sh makes for --fixture; the stale step is skipped"); return
        }
        defer { try? original.write(to: URL(fileURLWithPath: path)) }
        try? Data("{\"source\":\"store\",\"asks\":[]}".utf8).write(to: URL(fileURLWithPath: path))
        let cleared = await until(15) { store.refresh(); return store.asks.byAgent[far] == nil }
        report("a file that is not the peer feed takes the far asks away and leaves this Mac's own", cleared && store.asks.byAgent[ref(first, "w01:p2")] != nil, "far=\(store.asks.byAgent[far] != nil) local=\(store.asks.byAgent[ref(first, "w01:p2")] != nil)")
        try? original.write(to: URL(fileURLWithPath: path))
        let back = await until(15) { store.refresh(); return store.asks.byAgent[far] != nil }
        report("the node's file brings the far ask back", back, "far=\(store.asks.byAgent[far] != nil)")
    }
}
