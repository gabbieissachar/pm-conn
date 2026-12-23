// `--ui-check` steps for the toggle-off setup of Watch (README "Hiding a column", "The setup survives a change of view and of count"): which columns' content is hidden, and the cue and the reply
// count each holds, are still there after the window goes to the Editor view or the Herdr client view and back, after the number of columns is changed and changed back, and after a column's
// page is reloaded. A column the person closes, or replaces by another conversation, is no longer hidden, as before. Fixture only: the stand-in Herdr's agents (their states are moved with its
// `fake.set_state`) and the invented lite page.
//
//   CONN_UI_CHECK_ONLY=watch-keep ./run.sh --fixture --ui-check            (also part of the full --ui-check)
import SwiftUI
import ConnCore

@MainActor
enum WatchKeepCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP the toggle-off setup (needs the stand-in Herdr: the checks move its agents' states)"); return }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab)
        let agents = model.snapshot.prioritized.filter { $0.sessionID != nil }
        guard agents.count >= 5, let a = agents.first, let sa = a.sessionID, let b = agents.dropFirst().first, let sb = b.sessionID, let c = agents.dropFirst(2).first, let sc = c.sessionID,
              let extra = agents.dropFirst(3).first?.sessionID else { report("the toggle-off setup: five agents with a conversation", false, "agents=\(agents.count)"); return }
        let firstStates = agents.prefix(3).map { ($0.pane, $0.state) }
        defer {
            for (id, s) in firstStates { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]) }
            model.watchOn = false; model.watch.forgetEverything(); model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab
        }
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        func set(_ id: String, _ s: AgentState) async { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]); await until(6) { model.snapshot.agent(id)?.state == s } }
        func column(_ i: Int) -> WatchColumn? { model.watch.layout.slots.indices.contains(i) ? model.watch.layout.slots[i] : nil }
        func box(_ i: Int) -> WebBox? { column(i).flatMap { model.watch.boxes[$0.id] } }
        func index(_ s: String) -> Int? { model.watch.layout.index(of: s) }
        func hidden(_ s: String) -> Bool { model.watch.attention.isHidden(s) }
        func pending(_ s: String) -> Int { model.watch.attention.pending(for: s) }
        func cue(_ s: String) -> String { model.watch.attention.cue(for: s)?.rawValue ?? "-" }
        /// What the three sessions hold: hidden, cue, count.
        func held(_ ss: [String]) -> String { ss.map { "\(hidden($0) ? "hidden" : "shown")/\(cue($0))/\(pending($0))" }.joined(separator: " ") }
        func blurred(_ s: String) async -> Bool { guard let i = index(s) else { return false }; return await WatchFocusCheck.pageState(box(i)).blurred }
        let sessions = [sa, sb, sc]

        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.watch.forgetEverything()
        for (id, _) in firstStates { await set(id, .idle) }
        model.setWatchCount(3); model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in sessions { model.watch.open(session: s) }
        await WatchFocusCheck.settle(model, wait: wait)
        guard model.watch.layout.sessions == sessions else { report("the toggle-off setup: three columns showing the three agents", false, "columns=\(WatchFocusCheck.tails(model.watch.layout.slots.map { $0?.session }))"); return }
        // The setup: all three hidden; the first two have had a turn end while hidden (a cue and one reply each), the third none.
        for i in 0...2 { _ = model.watch.toggleHidden(column: i) }
        await WatchFocusCheck.settle(model, wait: wait)
        for id in [a.pane, b.pane] { await set(id, .working); await wait(0.6); await set(id, .idle) }
        await until(10) { pending(sa) == 1 && pending(sb) == 1 }
        var setup = held(sessions)
        report("the setup is three hidden columns, two of them holding a cue and one reply", setup == "hidden/finished/1 hidden/finished/1 hidden/-/0", "held=\(setup)")
        func same(_ what: String) async {
            let pages = [await blurred(sa), await blurred(sb), await blurred(sc)]
            report(what, model.watch.layout.sessions == sessions && held(sessions) == setup && pages.allSatisfy { $0 }, "columns=\(WatchFocusCheck.tails(model.watch.layout.slots.map { $0?.session })) held=\(held(sessions)) blurred=\(pages)")
        }

        // 1. To the Editor view and back (Watch is the Herdr area's other view: the toolbar's one button brings it back).
        model.mode = .editor; await wait(1.0)
        report("the Editor view is on and Watch is off", model.mode == .editor && !model.watchOn, "mode=\(model.mode.rawValue) watchOn=\(model.watchOn)")
        model.pressHerdrArea(); await WatchFocusCheck.settle(model, wait: wait)
        report("the toolbar's button brought Watch back", model.watchOn, "mode=\(model.mode.rawValue) watchOn=\(model.watchOn)")
        await same("after the Editor view and back, the same columns are hidden with their cues and counts, their pages blurred")

        // 1b. To the Herdr client view and back.
        model.mode = .herdr; await wait(1.0)
        model.pressHerdrArea(); await WatchFocusCheck.settle(model, wait: wait)
        await same("after the Herdr client view and back, the same columns are hidden with their cues and counts")

        // 2. Another number of columns and back: two, one, four, then three again.
        var from = 3
        for n in [2, 3, 1, 3, 4, 3] {
            model.setWatchCount(n); await WatchFocusCheck.settle(model, wait: wait)
            if n == 3 { await same("after going to \(from) columns and back to three, the same columns are hidden with their cues and counts") }
            from = n
        }

        // 2b. Count by count, what the setup holds when the number of columns is smaller: the sessions that still have a column keep their hidden state.
        model.setWatchCount(2); await WatchFocusCheck.settle(model, wait: wait)
        let two = model.watch.layout.sessions
        report("with two columns the sessions still in a column are hidden with their cues", two.allSatisfy { hidden($0) }, "columns=\(WatchFocusCheck.tails(model.watch.layout.slots.map { $0?.session })) held=\(held(two))")
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)

        // 3. A page reloaded in a hidden column is blurred before it is drawn again.
        model.watch.reloadAll()
        await WatchFocusCheck.settle(model, wait: wait)
        await same("after every column's page is reloaded, the columns are still hidden (pages blurred) with their cues and counts")

        // 4. What is written down holds the sessions that have no column now but are in a setup that can come back.
        model.setWatchCount(2); await WatchFocusCheck.settle(model, wait: wait)
        let kept = WatchAttention.decode(AppModel.defaults.data(forKey: WatchModel.hiddenKey))
        report("the settings keep the hidden state of a session whose column went with a smaller count", sessions.allSatisfy { kept.isHidden($0) }, "kept=\(sessions.map { kept.isHidden($0) })")
        // A hidden session with no column on screen still counts a turn that ends: it is waiting for you when its column is back.
        if let out = sessions.first(where: { index($0) == nil }), let agent = agents.first(where: { $0.sessionID == out }) {
            let had = pending(out)
            await set(agent.pane, .working); await wait(0.6); await set(agent.pane, .idle)
            await until(10) { pending(out) > had }
            report("a hidden session whose column is not on screen counts a turn that ends meanwhile", pending(out) == had + 1 && hidden(out), "pending \(had) -> \(pending(out))")
            setup = held(sessions)
        } else { report("a hidden session whose column is not on screen counts a turn that ends meanwhile", false, "every session has a column at two columns?") }
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        await same("... and back at three columns the strip says so, and the others are as they were")

        // 5. A column the person closes is no longer hidden, even when the session is in the setup of another count; a session that opens in a column afterwards is not hidden.
        model.setWatchCount(4); await WatchFocusCheck.settle(model, wait: wait)
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        if let i = index(sc) { model.watch.close(column: i) }
        report("closing a hidden column forgets it", !hidden(sc) && index(sc) == nil, "held=\(held([sc]))")
        model.setWatchCount(4); await WatchFocusCheck.settle(model, wait: wait)
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        report("... and a change of count does not bring it back", !hidden(sc), "held=\(held([sc]))")
        model.watch.open(session: sc); await WatchFocusCheck.settle(model, wait: wait)
        let scBlurred = await blurred(sc)
        report("... and the session opened again in a column is shown", index(sc) != nil && !hidden(sc) && !scBlurred, "held=\(held([sc]))")

        // 6. A column replaced by another conversation is no longer hidden either.
        model.watch.open(session: extra); await WatchFocusCheck.settle(model, wait: wait)
        let gone = model.watch.layout.sessions.contains(sa) ? sb : sa
        let extraBlurred = await blurred(extra)
        report("a conversation that takes a hidden column's place is shown, and the one it replaced is no longer hidden",
               index(extra) != nil && !hidden(extra) && !extraBlurred && index(gone) == nil && !hidden(gone), "replaced=\(WatchFocusCheck.tails([gone])) held=\(held([gone, extra]))")

        // The agents back as they were, and the snapshot says so before the next check reads them (see `WatchFocusCheck.putBack`); the restore in the defer above sends the same again.
        await WatchFocusCheck.putBack(model, firstStates.map { ($0.0, $0.1) }, wait: wait)
    }
}
