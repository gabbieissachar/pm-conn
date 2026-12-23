// `--ui-check` steps for an agent Herdr names no session for (README "A pane Herdr names no session for"). Herdr reports a pane's session only when its Claude hook is set up in the config
// folder the pane runs under, so a session under a second login (for example ~/.claude-personal-2) has none, and Cmd+K in Watch said the agent "has no
// conversation in the reader" although the reader had it. The reader's glance feed names the live pane that runs each conversation, and Conn now takes the conversation from there.
// The stand-in Herdr adds panes with no session, and the fixture's glance feed lists one live conversation named "hookless scout" in Herdr session "fake".
//
//   CONN_UI_CHECK_ONLY=feed-pane ./run.sh --fixture --ui-check
import SwiftUI
import ConnCore

@MainActor
enum FeedPaneCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else {
            print("ui-check: SKIP an agent Herdr names no session for (needs the stand-in Herdr: it adds a pane that has no session)")
            return
        }
        let conv = "00000000-0000-4000-8000-0000000000b1"
        let saved = (mode: model.mode, web: model.showWeb, tab: model.webTab, watch: model.watchOn, follows: model.readerFollows)
        defer { model.watchOn = saved.watch; model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.readerFollows = saved.follows }
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        let shotDir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"]
        model.showWeb = true; model.webTab = .reader; model.readerFollows = true; model.watchOn = false
        await wait(0.5)

        // The feed itself: the fixture's file is read, and names the pane.
        await until(6) { model.stars.panes.session(label: "hookless scout", herdr: "fake") == conv }
        report("the glance feed names the live pane \"hookless scout\" of Herdr session fake and its conversation", model.stars.panes.session(label: "hookless scout", herdr: "fake") == conv,
               "panes=\(model.stars.panes.live.map { "\($0.label)/\($0.herdr)" })")

        // 1. A Claude pane Herdr names no session for, named as in the feed.
        let scoutID = "w97:p1"
        let added = fake(model, "fake.add_pane", ["pane_id": scoutID, "label": "hookless scout", "state": "idle"])
        await until(6) { model.snapshot.agent(scoutID) != nil }
        guard added, let scout = model.snapshot.agent(scoutID) else { report("the stand-in adds a pane with no session", false, "added=\(added)"); return }
        report("Herdr's snapshot gives the pane no session (the field is omitted, as real Herdr does under a config folder with no Herdr hook)", scout.sessionID == nil && scout.name == "hookless scout", "session=\(scout.sessionID ?? "nil") name=\(scout.name)")

        // 2. The report: Cmd+K in Watch on that agent opens its conversation in a column, with no "no conversation in the reader" notice.
        model.watchOn = true
        model.setWatchCount(3)
        await wait(1.5)
        model.toastText = nil
        let columnsBefore = model.watch.layout.openCount
        model.select(.local(scoutID), via: .quickSwitcher)
        await wait(1.0)
        report("Cmd+K in Watch on the agent opens its conversation in a column (it said \"has no conversation in the reader\")",
               model.watch.layout.index(of: conv) != nil && model.toastText?.contains("no conversation") != true,
               "column=\(model.watch.layout.index(of: conv).map(String.init) ?? "none") toast=\(model.toastText ?? "nil") columns=\(model.watch.layout.openCount) was=\(columnsBefore)")
        report("the column's header names the agent and its state, not \"no agent\"", model.agent(forSession: conv)?.pane == scoutID && model.watchColumnLabel(conv) == "hookless scout",
               "agent=\(model.agent(forSession: conv)?.pane ?? "nil") label=\(model.watchColumnLabel(conv))")
        report("the reader's own address for the agent is the same conversation, in Watch and out of it", model.readerSession(for: scout) == conv, "reader=\(model.readerSession(for: scout) ?? "nil")")
        if let dir = shotDir { await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent("feed-pane-watch.png"), webSnapshots: false) }

        // 3. Out of Watch: choosing the agent opens its conversation in the Reader column and there is no "no transcript yet" notice.
        model.watchOn = false
        await wait(0.8)
        model.sidebarOpenAgent(scout)
        await wait(1.2)
        report("in the normal reader the agent's row opens its conversation too, with no 'no transcript yet' notice", model.selectedRef == .local(scoutID) && !model.readerHasNoTranscript, "selected=\(model.selectedRef?.description ?? "-") noTranscript=\(model.readerHasNoTranscript)")

        // 4. A pane no live conversation is named for still says so, and nothing stands in for it.
        model.watchOn = true
        await wait(1.0)
        let unlistedID = "w96:p1"      // its own space: the stand-in names a pane's tab after the space's first pane, and Conn names an agent by its tab when the pane has no label of its own
        let addedUnlisted = fake(model, "fake.add_pane", ["pane_id": unlistedID, "label": "unlisted scout", "state": "idle"])
        await until(6) { model.snapshot.agent(unlistedID) != nil }
        model.toastText = nil
        let columns = model.watch.layout.openCount
        model.select(.local(unlistedID), via: .quickSwitcher)
        await wait(0.8)
        report("a pane whose name no live conversation carries still has no conversation: the notice, and no column opens",
               addedUnlisted && model.toastText == "unlisted scout has no conversation in the reader" && model.watch.layout.openCount == columns,
               "added=\(addedUnlisted) toast=\(model.toastText ?? "nil") columns=\(model.watch.layout.openCount) was=\(columns)")

        // 5. Herdr's own session wins over the feed when it reports one.
        let late = "00000000-0000-4000-8000-0000000000b2"
        let reported = fake(model, "fake.set_session", ["pane_id": scoutID, "session": late])
        await until(6) { model.snapshot.agent(scoutID)?.sessionID == late }
        if let now = model.snapshot.agent(scoutID) {
            report("once Herdr names the session it is that one, not the feed's", reported && model.readerSession(for: now) == late, "reported=\(reported) reader=\(model.readerSession(for: now) ?? "nil")")
        } else { report("the pane is still there", false, "") }

        // 6. Two agents of one name: the name does not say which runs the conversation, so neither is given it.
        let twinID = "w95:p1"
        let addedTwin = fake(model, "fake.add_pane", ["pane_id": twinID, "label": "hookless scout", "state": "idle"])
        await until(6) { model.snapshot.agent(twinID) != nil }
        if let twin = model.snapshot.agent(twinID) {
            report("two agents with one name (here one with a session, one without): the feed's conversation is given to neither by name", addedTwin && twin.sessionID == nil && model.readerSession(for: twin) == nil && model.agent(forSession: conv) == nil,
                   "added=\(addedTwin) twin=\(model.readerSession(for: twin) ?? "nil") agent=\(model.agent(forSession: conv)?.pane ?? "nil")")
        } else { report("the stand-in adds a second pane", false, "added=\(addedTwin)") }
    }
}
