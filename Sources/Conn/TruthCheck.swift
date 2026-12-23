// `--ui-check` steps for what the sidebar says is true (ROADMAP L8, L22, L7, L16), through the app model against the stand-in Herdr:
//   1. quiet: a working agent nothing is heard about turns quiet after `quietAfter` (here 2 s) and reads differently from a live one in glyph and in words; an event
//      makes it live again; idle, done and blocked agents never go quiet.
//   2. seen: picking a finished agent drops the Dock badge and the waiting count by one and Cmd+J skips it; a blocked agent stays counted; the same agent finishing again
//      counts again; the marks round-trip through the app's own preferences key.
//   3. the ladder: the stand-in goes away for 4 s: every row reads "reconnecting" with its last known state and age, the first failed hop is the Herdr socket and the
//      hops after it are unchecked; when it returns the rows are live and the ladder is ok (the reader and organizer are "fixture data" here).
//   4. restart: the stand-in comes back with only 5 agents: the strip says how many returned, the rest stay listed as "not found" (the list is never empty), one that reports
//      again leaves the not-found list, and the rest return at the end.
//
//   CONN_UI_CHECK_ONLY=truth ./run.sh --fixture --ui-check        the steps in one launch (also part of the full --ui-check, last: it takes the stand-in's agents away and gives them back,
//                                                                 and adds agents of its own that the stand-in cannot remove)
//   CONN_UI_CHECK_SHOT_DIR=DIR   writes the pictures of the rows (live, quiet, last known), the strip and the ladder (add --dark for the dark ones)
import SwiftUI
import ConnCore

@MainActor
enum TruthCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any] = [:]) -> [String: Any]? {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return nil }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5), reply["error"] == nil else { return nil }
        return reply
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP the sidebar's truth (needs the stand-in Herdr: it has an outage control and Herdr's counters)"); return }
        // Every wait here returns the moment its state holds, so its limit only matters when something is slow (a load average of 30 and more has made a fixed 5 s too short).
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        let saved = (quietAfter: model.quietAfter, sidebar: model.sidebarVisible, mode: model.mode)
        defer { model.quietAfter = saved.quietAfter; model.sidebarVisible = saved.sidebar; model.mode = saved.mode }
        model.sidebarVisible = true
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }
        let shotDir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"]
        let shooting = shotDir != nil
        func ladderShot(_ name: String) {
            guard let d = shotDir else { return }
            Capture.render(LinkLadderView().environmentObject(model).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, model.themeIsDark ? .dark : .light),
                           to: URL(fileURLWithPath: d).appendingPathComponent(name))
        }

        // Agents of our own, so the stand-in's invented ones are left alone: one that works and stays quiet, an idle one, a finished one, a blocked one, a second working
        // one that is kept live, and a second finished one.
        let ids = (quiet: "w80:p1", idle: "w80:p2", done: "w80:p3", blocked: "w80:p4", live: "w80:p5", done2: "w80:p6")
        for (id, label, state) in [(ids.quiet, "quiet builder", "working"), (ids.idle, "idle agent", "idle"), (ids.done, "finished agent", "done"),
                                   (ids.blocked, "asking agent", "blocked"), (ids.live, "busy builder", "working"), (ids.done2, "second finish", "done")] {
            _ = fake(model, "fake.add_pane", ["pane_id": id, "label": label, "state": state, "agent": "claude", "workspace_id": "ws-" + id.replacingOccurrences(of: ":", with: "-")])
        }
        let own = [ids.quiet, ids.idle, ids.done, ids.blocked, ids.live, ids.done2]
        await until(30) { own.allSatisfy { model.store.snapshot.agent($0) != nil } }
        // For the pictures only: the invented agents are put to idle so the rows these steps act on sit at the top of the sidebar, and their asks marked read.
        if shooting {
            for a in model.store.snapshot.agents where !a.pane.hasPrefix("w80") { _ = fake(model, "fake.set_state", ["pane_id": a.pane, "state": "idle"]) }
            for ask in model.openAsks.listed().values { model.openAsks.markRead(ask) }
            await wait(1.0)
        }
        defer { if shooting { model.openAsks.clearRead() } }
        func status(_ id: String) -> AgentRowStatus? { model.snapshot.agent(id).map { model.rowStatus(for: $0, now: Date()) } }
        func isLiveState(_ s: AgentRowStatus?) -> Bool { if case .state? = s?.glyph { return true } else { return false } }
        func setState(_ id: String, _ state: String) async {
            _ = fake(model, "fake.set_state", ["pane_id": id, "state": state])
            await until(30) { model.store.snapshot.agent(id)?.state.rawValue == state }
        }

        // 1. Quiet.
        model.quietAfter = 3600
        if shooting { await wait(5.5); await ControlCheck.shot("truth-0-live.png") }       // the rows are asked again every 5 s
        model.quietAfter = 3
        await until(30) { status(ids.quiet)?.glyph == .quiet }
        await setState(ids.live, "blocked"); await setState(ids.live, "working")          // heard just now
        let quiet = status(ids.quiet), busy = status(ids.live)
        report("a working agent nothing was heard about for 3 s reads quiet, in a glyph and in words of its own",
               quiet?.glyph == .quiet && quiet?.words.hasPrefix("quiet ") == true,
               "glyph=\(String(describing: quiet?.glyph)) words=\(quiet?.words ?? "-")")
        report("a working agent that just changed reads as it always did, and differs from the quiet one in glyph and words",
               isLiveState(busy) && busy?.words == "working" && busy?.glyph != quiet?.glyph && busy?.words != quiet?.words,
               "busy glyph=\(String(describing: busy?.glyph)) words=\(busy?.words ?? "-")")
        report("an idle, a finished and a blocked agent never read quiet, however long nothing is heard",
               [ids.idle, ids.done, ids.blocked].allSatisfy { isLiveState(status($0)) },
               "idle=\(status(ids.idle)?.words ?? "-") done=\(status(ids.done)?.words ?? "-") blocked=\(status(ids.blocked)?.words ?? "-")")
        if shooting { await wait(5.5); await ControlCheck.shot("truth-1-quiet.png") }
        await setState(ids.quiet, "blocked"); await setState(ids.quiet, "working")
        await until(10) { isLiveState(status(ids.quiet)) }
        report("an event about the quiet agent makes it live again", isLiveState(status(ids.quiet)) && status(ids.quiet)?.words == "working", "words=\(status(ids.quiet)?.words ?? "-")")
        model.quietAfter = 3600                                                          // the rest of the steps do not want a quiet row

        // 2. Seen.
        func badge() -> String { NSApplication.shared.dockTile.badgeLabel ?? "" }
        let n0 = model.waiting.count
        report("a finished agent and a blocked one are counted before anything is picked", model.waiting.contains { $0.pane == ids.done } && model.waiting.contains { $0.pane == ids.blocked },
               "waiting=\(n0)")
        model.select(.local(ids.done))
        await until(10) { model.waiting.count == n0 - 1 }
        report("picking a finished agent drops the waiting count and the Dock badge by one",
               model.waiting.count == n0 - 1 && badge() == (n0 - 1 > 0 ? "\(n0 - 1)" : ""), "waiting=\(model.waiting.count) was \(n0) badge='\(badge())'")
        // Cmd+J's own entry point, with the seen agent selected and with the blocked one selected: neither asks for the seen agent.
        let jumpFromSeen = model.nextWaitingTarget()
        model.select(.local(ids.blocked)); await wait(0.3)
        let jumpFromBlocked = model.nextWaitingTarget()
        model.select(.local(ids.done)); await wait(0.3)
        report("Cmd+J skips the seen agent, and Herdr's own record is untouched (still done)",
               !model.waitingTargets.contains(.herdr(.local(ids.done))) && jumpFromSeen != .herdr(.local(ids.done)) && jumpFromBlocked != .herdr(.local(ids.done))
                   && model.store.snapshot.agent(ids.done)?.state == .done && model.snapshot.agent(ids.done)?.state == .idle,
               "shown=\(model.snapshot.agent(ids.done)?.state.label ?? "-") herdr=\(model.store.snapshot.agent(ids.done)?.state.label ?? "-") next from seen=\(String(describing: jumpFromSeen)) from blocked=\(String(describing: jumpFromBlocked))")
        model.select(.local(ids.blocked)); await wait(0.5)
        report("picking a blocked agent changes nothing: it stays counted", model.waiting.count == n0 - 1 && model.snapshot.agent(ids.blocked)?.state == .blocked,
               "waiting=\(model.waiting.count) blocked=\(model.snapshot.agent(ids.blocked)?.state.label ?? "-")")
        await setState(ids.done, "working"); await setState(ids.done, "done")
        await until(10) { model.waiting.count == n0 }
        report("the same agent finishing again counts again", model.waiting.count == n0 && model.snapshot.agent(ids.done)?.state == .done, "waiting=\(model.waiting.count) was \(n0)")
        model.select(.local(ids.done)); await wait(0.3)
        let savedMarks = AppModel.defaults.dictionary(forKey: AppModel.seenKey(fixture: true))
        report("the marks are saved under the app's own key and read back the same",
               savedMarks?.isEmpty == false && SeenMarks(decoding: savedMarks) == model.seen && !model.seen.isEmpty,
               "saved=\(savedMarks?.count ?? 0) marks=\(model.seen.marked.count)")
        model.seen = SeenMarks(); AppModel.defaults.removeObject(forKey: AppModel.seenKey(fixture: true))
        model.refreshDockBadge()

        // 3. The link goes away for 4 s and comes back.
        let allIDs = model.store.snapshot.agents.map(\.pane)
        let wentAt = Date()
        _ = fake(model, "fake.outage", ["seconds": 4.0, "keep": allIDs])
        await until(10) { model.ladder.firstFailed?.hop == .herdrSocket && model.rowsAreLastKnown }
        let reconnectedIn = Date().timeIntervalSince(wentAt)
        let rows = model.snapshot.agents.map { model.rowStatus(for: $0, now: Date()) }
        report("with the stand-in gone every row reads reconnecting with its last known state and age (not by colour alone)",
               !rows.isEmpty && rows.allSatisfy { $0.glyph == .lastKnown && $0.words == "reconnecting" && $0.detail?.hasPrefix("last known: ") == true },
               "rows=\(rows.count) first=\(rows.first?.words ?? "-") / \(rows.first?.detail ?? "-") after \(String(format: "%.1f", reconnectedIn)) s")
        report("the ladder names the Herdr socket as the first failed hop and leaves the hops after it unchecked",
               model.ladder.firstFailed?.hop == .herdrSocket && model.ladder.state(.herdrSession)?.status.kind == .unchecked && model.ladder.state(.paneStream)?.status.kind == .unchecked
                   && model.ladder.headline(now: Date())?.hasPrefix("Herdr socket failed") == true,
               "headline=\(model.ladder.headline(now: Date()) ?? "-")")
        if shooting { await ControlCheck.shot("truth-3-last-known.png"); ladderShot("truth-3-ladder-failed.png") }
        // The ladder is refreshed a moment after the link changes (the app hops to the main queue first), so the step waits for it too.
        await until(60) { model.store.link == .live && model.rowsAreLive && model.ladder.firstFailed == nil }
        report("when the stand-in returns the rows are live again and the ladder has nothing failed",
               model.store.link == .live && model.rowsAreLive && model.ladder.firstFailed == nil && model.ladder.state(.herdrSocket)?.status == .ok && model.ladder.state(.herdrSession)?.status == .ok
                   && model.ladder.state(.reader)?.status.kind == .unchecked && model.ladder.state(.organizer)?.status.kind == .unchecked,
               "link=\(model.store.link) ladder=\(model.ladder.hops.map { "\($0.hop.title): \($0.status.word)" }.joined(separator: ", "))")
        if shooting { ladderShot("truth-3-ladder-ok.png") }

        // 4. The stand-in comes back with only 5 of its agents.
        let before = model.store.snapshot.agents
        let kept = Array(before.prefix(5)).map(\.pane)
        _ = fake(model, "fake.outage", ["seconds": 2.0, "keep": kept])
        await until(60) { model.store.link == .live && model.store.snapshot.agents.count == kept.count && model.restartReport?.missing.count == before.count - kept.count }
        let r = model.restartReport
        report("the report says how many agents returned and how many did not",
               r?.before == before.count && r?.missing.count == before.count - kept.count && model.restartStrip(now: Date())?.text.contains("5 of \(before.count) agents returned, \(before.count - 5) not found") == true,
               "before=\(r?.before ?? -1) missing=\(r?.missing.count ?? -1) strip=\(model.restartStrip(now: Date())?.text ?? "-")")
        report("the agents that did not come back stay listed as not found: the list is never empty",
               model.notFoundRows.count == before.count - kept.count && model.snapshot.agents.count == kept.count && Set(model.notFoundRows.map(\.id)).isDisjoint(with: Set(kept)),
               "notFound=\(model.notFoundRows.count) live=\(model.snapshot.agents.count)")
        if shooting { await wait(0.5); await ControlCheck.shot("truth-4-restart.png") }
        // A regression that lists nobody must fail this step, not stop the whole run.
        guard let first = model.notFoundRows.first?.id else {
            report("an agent that reports again leaves the not-found list on its own", false, "no agent was listed as not found")
            _ = fake(model, "fake.return_panes")
            await until(30) { model.store.snapshot.agents.count == before.count }
            model.dismissRestartReport()
            return
        }
        _ = fake(model, "fake.return_panes", ["pane_ids": [first]])
        await until(30) { model.notFoundRows.count == before.count - kept.count - 1 }
        report("an agent that reports again leaves the not-found list on its own",
               !model.notFoundRows.contains { $0.id == first } && model.snapshot.agent(first) != nil && model.notFoundRows.count == before.count - kept.count - 1,
               "notFound=\(model.notFoundRows.count)")
        _ = fake(model, "fake.return_panes")
        await until(30) { model.store.snapshot.agents.count == before.count && model.notFoundRows.isEmpty }
        report("when the rest return nothing is listed as not found and the strip counts no one missing",
               model.notFoundRows.isEmpty && (model.restartStrip(now: Date())?.missing ?? 0) == 0 && model.snapshot.agents.count == before.count,
               "notFound=\(model.notFoundRows.count) agents=\(model.snapshot.agents.count) of \(before.count)")
        model.dismissRestartReport()
    }
}

extension AppModel {
    /// Every row the sidebar shows reads last known (the link is down or coming back).
    var rowsAreLastKnown: Bool {
        let now = Date()
        let a = snapshot.agents
        return !a.isEmpty && a.allSatisfy { rowStatus(for: $0, now: now).glyph == .lastKnown }
    }

    /// Every row reads as a live state (no quiet, no last known).
    var rowsAreLive: Bool {
        let now = Date()
        let a = snapshot.agents
        return !a.isEmpty && a.allSatisfy { if case .state = rowStatus(for: $0, now: now).glyph { return true } else { return false } }
    }
}
