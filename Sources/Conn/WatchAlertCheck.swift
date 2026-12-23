// `--ui-check` steps for the replies a hidden Watch column counts (README "Hiding a column", "A turn an alert started is not a reply waiting"): a hidden session's turn that a watcher
// alert or wake-up started is not counted, one a message started is, a turn the feed has not caught up with waits for it, and a session the feed says nothing of counts as it always did.
// Fixture only: the stand-in Herdr's agents (their states are moved with its `fake.set_state`) and a scratch copy of the reader's glance feed that this check rewrites the way the reader
// does (`run.sh --fixture` makes the copy and points `CONN_READER_GLANCE` at it; a launch without it skips these steps).
//
//   CONN_UI_CHECK_ONLY=watch-alerts ./run.sh --fixture --ui-check            (also part of the full --ui-check)
import SwiftUI
import ConnCore

@MainActor
enum WatchAlertCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    /// What the feed says of one conversation: when the newest exchange an alert or wake-up started began, and when the newest one a person's or another session's message started began.
    /// `nil` writes no such field at all (a reader that does not say, or a conversation it has not seen).
    struct Marks { var wake: Double?; var message: Double?; var listed = true }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP replies an alert started (needs the stand-in Herdr: the checks move its agents' states)"); return }
        guard ProcessInfo.processInfo.environment["CONN_READER_GLANCE"] != nil, let feedURL = model.stars.glanceFile,
              let original = try? Data(contentsOf: feedURL), let base = (try? JSONSerialization.jsonObject(with: original)) as? [String: Any] else {
            print("ui-check: SKIP replies an alert started (needs CONN_READER_GLANCE to name a scratch copy of the glance feed: ./run.sh --fixture makes one)"); return
        }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab)
        let agents = model.snapshot.prioritized.filter { $0.sessionID != nil }
        guard agents.count >= 3, let a = agents.first, let sa = a.sessionID, let b = agents.dropFirst().first, let sb = b.sessionID, let c = agents.dropFirst(2).first, let sc = c.sessionID else {
            report("replies an alert started: three agents with a conversation", false, "agents=\(agents.count)"); return
        }
        let firstStates = agents.prefix(3).map { ($0.pane, $0.state) }
        defer {
            try? original.write(to: feedURL, options: .atomic)
            for (id, s) in firstStates { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]) }
            model.watchOn = false; model.watch.forgetEverything(); model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab
        }
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        func set(_ id: String, _ s: AgentState) async { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]); await until(6) { model.snapshot.agent(id)?.state == s } }
        func column(_ i: Int) -> WatchColumn? { model.watch.layout.slots[i] }
        func pending(_ i: Int) -> Int { column(i).map { model.watch.pending($0) } ?? -1 }
        func cue(_ i: Int) -> WatchCue? { column(i).flatMap { model.watch.cue($0) } }
        func hidden(_ i: Int) -> Bool { column(i).map { model.watch.isHidden($0) } ?? false }
        /// The feed as the reader writes it: the base conversations, with these sessions' marks; the file is replaced in one rename.
        func feed(_ marks: [String: Marks]) {
            var root = base
            var conversations = (base["conversations"] as? [[String: Any]]) ?? []
            for (session, m) in marks {
                let at = conversations.firstIndex { (($0["ids"] as? [String]) ?? []).contains(session) || ($0["id"] as? String) == session }
                if !m.listed { if let at = at { conversations.remove(at: at) }; continue }
                var record = at.map { conversations[$0] } ?? ["id": session, "ids": [session]]
                record.removeValue(forKey: "wake_at"); record.removeValue(forKey: "message_at")
                if let w = m.wake { record["wake_at"] = w }
                if let x = m.message { record["message_at"] = x }
                if let at = at { conversations[at] = record } else { conversations.append(record) }
            }
            root["conversations"] = conversations
            root["as_of"] = Date().timeIntervalSince1970
            try? JSONSerialization.data(withJSONObject: root).write(to: feedURL, options: .atomic)
        }
        let nowAt = { Date().timeIntervalSince1970 }
        let long = 3600.0
        let settle = WatchAttention.settle

        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.watch.forgetEverything()
        for (id, _) in firstStates { await set(id, .idle) }
        model.setWatchCount(3); model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in [sa, sb, sc] { model.watch.open(session: s) }
        await WatchFocusCheck.settle(model, wait: wait)
        guard model.watch.layout.sessions == [sa, sb, sc] else { report("replies an alert started: three columns showing the three agents", false, "columns=\(WatchFocusCheck.tails(model.watch.layout.slots.map { $0?.session }))"); return }
        for i in 0...2 { _ = model.watch.toggleHidden(column: i) }
        await WatchFocusCheck.settle(model, wait: wait)
        report("the three columns are hidden with no reply counted", (0...2).allSatisfy { hidden($0) && pending($0) == 0 && cue($0) == nil }, "pending=\((0...2).map(pending))")
        /// Reset one column: shown, then hidden again, which starts its count over.
        func reset(_ i: Int) async { _ = model.watch.toggleHidden(column: i); await wait(0.5); _ = model.watch.toggleHidden(column: i); await wait(0.3) }

        // A. A turn a watcher alert started (the reader: the newest exchange of the conversation began as a wake-up, and no message has begun one since): not a reply waiting.
        feed([sa: Marks(wake: nowAt(), message: nowAt() - long)])
        await wait(0.3)
        await set(a.pane, .working); await wait(1.2); await set(a.pane, .idle)
        await wait(settle + 2.0)
        await WatchFocusCheck.shot("watch-alert-1-alert-turn.png")
        report("a hidden session's turn that an alert started ends: no cue, no reply counted", pending(0) == 0 && cue(0) == nil && hidden(0), "pending=\(pending(0)) cue=\(String(describing: cue(0)))")

        // B. A turn a person's message started counts, as it always did.
        feed([sb: Marks(wake: nowAt() - long, message: nowAt())])
        await wait(0.3)
        await set(b.pane, .working); await wait(1.2); await set(b.pane, .idle)
        await until(settle + 5) { cue(1) != nil }
        await WatchFocusCheck.shot("watch-alert-2-message-turn.png")
        report("a turn a message started ends while hidden: the cue and one reply", cue(1) == .finished && pending(1) == 1, "pending=\(pending(1)) cue=\(String(describing: cue(1)))")

        // C. A run an alert started that a message joined (the message began an exchange in the same run) is a reply the person's message asked for.
        feed([sc: Marks(wake: nowAt(), message: nowAt() + 1)])
        await wait(0.3)
        await set(c.pane, .working); await wait(1.2); await set(c.pane, .idle)
        await until(settle + 5) { cue(2) != nil }
        report("an alert's turn with a message in the same run counts: the cue and one reply", cue(2) == .finished && pending(2) == 1, "pending=\(pending(2)) cue=\(String(describing: cue(2)))")

        // D. An alert's turn that ends waiting on the person (a permission prompt) still needs them: the cue and the count stand.
        await reset(0)
        feed([sa: Marks(wake: nowAt(), message: nowAt() - long)])
        await wait(0.3)
        await set(a.pane, .working); await wait(0.8); await set(a.pane, .blocked)
        await until(settle + 5) { cue(0) != nil }
        report("an alert's turn that ends blocked on a prompt raises \"needs you\" with one reply", cue(0) == .needsYou && pending(0) == 1, "pending=\(pending(0)) cue=\(String(describing: cue(0)))")

        // E. The feed has not caught up with the turn (its newest exchange is older than the turn): the end waits for it, and when it says an alert began the turn, nothing is counted.
        await reset(1)
        feed([sb: Marks(wake: nowAt() - long, message: nowAt() - long)])
        await wait(0.3)
        await set(b.pane, .working); await wait(1.0); await set(b.pane, .idle)
        await wait(settle + 1.5)
        report("the feed is behind the turn: the end waits a little for it, no cue yet", pending(1) == 0 && cue(1) == nil, "pending=\(pending(1)) cue=\(String(describing: cue(1)))")
        feed([sb: Marks(wake: nowAt() - 1, message: nowAt() - long)])
        await wait(WatchAttention.feedGrace + 1.0)
        report("... the feed then says an alert began it: nothing is counted", pending(1) == 0 && cue(1) == nil, "pending=\(pending(1)) cue=\(String(describing: cue(1)))")

        // F. A feed that never catches up: the turn is counted after the wait, as it always was.
        await reset(2)
        feed([sc: Marks(wake: nowAt() - long, message: nowAt() - long)])
        await wait(0.3)
        await set(c.pane, .working); await wait(1.0); await set(c.pane, .idle)
        await wait(settle + 1.5)
        report("a feed that is behind holds the count back for now", pending(2) == 0 && cue(2) == nil, "pending=\(pending(2))")
        await until(WatchAttention.feedGrace + 3) { cue(2) != nil }
        report("... and when it has not caught up in time the turn is counted as before", cue(2) == .finished && pending(2) == 1, "pending=\(pending(2)) cue=\(String(describing: cue(2)))")

        // G. A session the feed says nothing of (not listed, or listed with no word of who began a turn) is counted at once, with no wait.
        await reset(0)
        feed([sa: Marks(wake: nil, message: nil)])
        await wait(0.3)
        await set(a.pane, .working); await wait(1.0); await set(a.pane, .idle)
        await until(settle + 2.5) { cue(0) != nil }
        report("a conversation the feed gives no starts for is counted as soon as the turn has settled", cue(0) == .finished && pending(0) == 1, "pending=\(pending(0)) cue=\(String(describing: cue(0)))")
        await reset(1)
        feed([sb: Marks(wake: nil, message: nil, listed: false)])
        await wait(0.3)
        await set(b.pane, .working); await wait(1.0); await set(b.pane, .idle)
        await until(settle + 2.5) { cue(1) != nil }
        report("a session the feed does not list is counted as soon as the turn has settled", cue(1) == .finished && pending(1) == 1, "pending=\(pending(1)) cue=\(String(describing: cue(1)))")

        // The agents back as they were, and the snapshot says so before the next check reads them (see `WatchFocusCheck.putBack`); the restore in the defer above sends the same again.
        await WatchFocusCheck.putBack(model, firstStates.map { ($0.0, $0.1) }, wait: wait)
    }
}
