// `--ui-check` steps for opening the conversation of another machine's agent (README "Machines", Asks and Watch), on stand-ins only: no ssh, no node, no real Herdr, no real reader.
//
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=far-sessions ./run.sh --fixture --fixture-machines 2 --ui-check
//
// The reader's merged list is made up here and handed to the app as the loop that reads `live/index.json` hands it (`takeIndex`); the two reader pages are the invented ones
// (`fixture-reader.html` for the embedded page, `fixture-lite.html` for the lite page). Before the list holds a far conversation: the notice and no Watch column, as when it was
// reported. With it: the AGENTS row, Cmd+K and Cmd+J open it, in the Reader column and in Watch; the header of a column names the machine, also once the machine is down.
//
// Run it on its own: it ends by stopping mac2's stand-in.
//
// A launch whose first machine is a remote one (the stand-in ssh relays to the stand-in Herdr) runs the steps of `remoteFirst` instead:
//
//   CONN_REMOTE_SSH=$PWD/tools/fake-ssh-relay.py CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=far-sessions ./run.sh --fixture --remote mbp=standin:fake --ui-check
import SwiftUI
import ConnCore
import ConnReader

@MainActor
enum FarSessionsCheck {
    private static let scout = "00000000-0000-4000-8000-000000000301"      // Herdr's session of mac2's w01:p1
    private static let scoutAsk = "00000000-0000-4000-8000-0000000000a1"   // the one its ask names (peer-asks.json): a later session of the same conversation
    private static let builder = "00000000-0000-4000-8000-000000000302"    // w01:p2
    private static let builderOld = "00000000-0000-4000-8000-000000000312" // what it was before a /clear
    private static let unlisted = "00000000-0000-4000-8000-000000000303"   // a third far agent the list does not have

    /// The merged list as the node writes it (`peers.js`, `merge`): the machines block and the far entries, each with its machine.
    private static func index(_ entries: [(ids: [String], pane: String)], machine: String) -> LiveIndex? {
        let conversations: [[String: Any]] = entries.map { e in
            ["id": e.ids[e.ids.count - 1], "ids": e.ids, "object": "m/\(machine)/s/\(e.ids[e.ids.count - 1]).json", "stamp": "0123456789abcdef", "machine": machine, "pane": ["label": e.pane, "live": true]]
        }
        let body: [String: Any] = ["as_of": 1_793_955_600, "conversations": conversations,
                                   "machines": [["id": "mac", "label": "mac", "self": true, "status": "up"], ["id": machine, "label": machine, "status": "up"]]]
        return (try? JSONSerialization.data(withJSONObject: body)).flatMap { try? JSONDecoder().decode(LiveIndex.self, from: $0) }
    }

    /// Leave the embedded page's address as the reader's own page does (`setAddress` in its template): the first 8 characters of the id. The stand-in page keeps the whole id.
    private static func shortenAddress(_ model: AppModel, _ session: String, until: (Double, () -> Bool) async -> Bool) async -> Bool {
        let short = String(session.prefix(8))
        _ = try? await model.readerColumnBox.webView.evaluateJavaScript("history.replaceState(null, '', '#s=\(short)'); true")
        return await until(10) { model.readerShownSession == short }
    }

    /// The agents of a `--remote` launch's own machine: the merged list names that machine for their conversations, and they open them.
    private static func remoteFirst(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let own = model.primaryMachineID.rawValue
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        let saved = (mode: model.mode, web: model.showWeb, tab: model.webTab, watch: model.watchOn, follows: model.readerFollows)
        defer { model.watchOn = saved.watch; model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.readerFollows = saved.follows }
        model.mode = .agent; model.showWeb = true; model.webTab = .reader; model.readerFollows = true; model.watchOn = false
        let up = await until { model.store.link == .live && model.snapshot.agents.filter { $0.sessionID != nil }.count > 1 }
        let agents = model.snapshot.agents.filter { $0.sessionID != nil }
        guard up, own != MachineID.local.rawValue, let other = agents.first, let agent = agents.dropFirst().first, let session = agent.sessionID,
              let listed = index([(ids: [session], pane: "listed")], machine: own), let elsewhere = index([(ids: [session], pane: "copied over")], machine: "elsewhere"), let none = index([], machine: own) else {
            report("the first machine is a remote one and its agents have sessions", false, "machine=\(own) agents=\(agents.count)"); return
        }
        func state() -> String { "session=\(model.readerSession(for: agent) ?? "-") shown=\(model.readerShownSession ?? "-") notice=\(model.readerHasNoTranscript) columns=\(model.watch.layout.sessions) toast=\(model.toastText ?? "nil")" }
        // Selected before the list holds it: the id goes to the embedded page as it is, and the column moves to the lite page when the list comes to hold it.
        model.select(agent.id, via: .quickSwitcher)
        let pinned = await until(10) { model.readerShownSession == session && model.readerColumnBox.phase == .ready && !model.readerShowsFar }
        let before = await shortenAddress(model, session, until: until) && pinned
        model.takeIndex(listed)
        let moved = await until(10) { model.readerShowsFar && model.readerShownSession == session }
        report("in a --remote launch, the Reader column moves to the lite page without another click when the list comes to hold the conversation it shows",
               before && moved && model.readerColumnBox.webView.url?.lastPathComponent == "fixture-lite.html" && !model.readerHasNoTranscript, "before=\(before) far=\(model.readerShowsFar) page=\(model.readerColumnBox.webView.url?.lastPathComponent ?? "-") \(state())")
        model.takeIndex(none); await wait(0.8)
        report("and it stays there when the list drops the conversation", model.readerShowsFar && model.readerShownSession == session, "far=\(model.readerShowsFar) \(state())")
        model.takeIndex(listed)
        model.select(other.id); await wait(1.0)
        model.select(agent.id, via: .quickSwitcher)
        let shown = await until(10) { model.readerShownSession == session }
        report("in a --remote launch, an agent of that machine opens its conversation in the Reader column when the list holds it for that machine", shown && !model.readerHasNoTranscript, state())
        model.select(other.id); await wait(0.6)
        model.watchOn = true; model.setWatchCount(3); await wait(1.0)
        for i in 0..<3 { model.watch.close(column: i) }
        model.toastText = nil
        model.select(agent.id, via: .quickSwitcher); await wait(1.0)
        report("and in Watch it gets a column whose header names it", model.watch.layout.index(of: session) != nil && model.agent(forSession: session)?.id == agent.id && model.toastText == nil, state())
        for i in 0..<3 { model.watch.close(column: i) }
        model.takeIndex(elsewhere)
        model.select(other.id); await wait(0.6)
        for i in 0..<3 { model.watch.close(column: i) }
        model.select(agent.id, via: .quickSwitcher); await wait(1.0)
        report("while an id the list holds for a third machine opens nothing for it", model.readerSession(for: agent) == nil && model.watch.layout.index(of: session) == nil, state())
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        if model.config.fixture, model.remote != nil { await remoteFirst(model: model, report: report, wait: wait); return }
        guard model.config.fixture, model.machines.count > 1, let second = model.machines.dropFirst().first, second.kind == .standIn, !model.nativeReaderOn, !model.web.livePage else {
            print("ui-check: SKIP another machine's conversations (needs a launch with --fixture --fixture-machines 2, the embedded reader page)"); return
        }
        let first = model.primaryMachine, b = second.id.rawValue
        func ref(_ m: Machine, _ pane: String) -> AgentRef { AgentRef(machine: m.id, pane: pane) }
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func drawn(_ box: WebBox) async -> Int {
            (try? await box.webView.evaluateJavaScript("document.querySelectorAll('[data-turn]').length")) as? Int ?? 0
        }
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        // `web: false` for a picture of the notice: a web view's own picture is laid over everything drawn above it (`Capture.window`).
        func shot(_ name: String, web: Bool = true) async { if let d = shots { await wait(0.5); await Capture.window(to: d.appendingPathComponent(name), webSnapshots: web) } }
        let far = ref(second, "w01:p1"), far2 = ref(second, "w01:p2"), far3 = ref(second, "w01:p3"), near = ref(first, "w01:p1")
        let saved = (mode: model.mode, web: model.showWeb, tab: model.webTab, watch: model.watchOn, follows: model.readerFollows)
        defer { model.watchOn = saved.watch; model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.readerFollows = saved.follows; model.openAsks.clearRead(); model.nativeReaderOn = false }
        model.openAsks.clearRead(); model.openAsks.showRead = false
        model.mode = .agent; model.showWeb = true; model.webTab = .reader; model.readerFollows = true; model.watchOn = false
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }

        let up = await until { model.fleet.takingPart.count == 2 && model.fleet.member(second.id)?.snapshot.agents.count == 4 }
        for (pane, session) in [("w01:p1", scout), ("w01:p2", builder), ("w01:p3", unlisted)] { _ = FleetCheck.call(second, "fake.set_session", ["pane_id": pane, "session": session]) }
        _ = FleetCheck.call(second, "fake.set_state", ["pane_id": "w01:p1", "state": "blocked"])
        let set = await until { model.fleet.agent(far)?.sessionID == scout && model.fleet.agent(far2)?.sessionID == builder && model.fleet.agent(far3)?.sessionID == unlisted && model.openAsks.asks.byAgent[far] != nil }
        guard up, set, let farAsk = model.openAsks.asks.byAgent[far], let farAgent = model.fleet.agent(far), let farAgent2 = model.fleet.agent(far2) else {
            report("both machines are up, the far agents have sessions of their own and the far ask is read", false, "up=\(up) set=\(set)"); return
        }
        report("both machines are up, the far agents have sessions of their own and the far ask is read", true, "")
        model.select(near); await wait(1.0)

        // 1. The reader lists no far conversation yet: what was reported. The notice, and no column.
        model.select(far, via: .quickSwitcher); await wait(0.8)
        report("while the reader's list does not hold it, Cmd+K on a far agent shows \"No transcript from \(b) here yet\" and opens nothing",
               model.readerHasNoTranscript && model.noTranscriptMachine == b && model.readerSession(for: farAgent) == nil && !model.readerShowsFar,
               "notice=\(model.noTranscriptMachine ?? "-") session=\(model.readerSession(for: farAgent) ?? "-") far=\(model.readerShowsFar)")
        model.watchOn = true; model.setWatchCount(3); await wait(1.0)
        for i in 0..<3 { model.watch.close(column: i) }
        model.toastText = nil
        model.select(far, via: .quickSwitcher); await wait(0.6)
        report("and in Watch it says the same in its notice, with no column", model.toastText == "No transcript from \(b) here yet" && model.watch.layout.openCount == 0,
               "toast=\(model.toastText ?? "nil") columns=\(model.watch.layout.sessions)")
        model.watchOn = false; await wait(0.6)

        // 2. The reader's list now holds two of its conversations: the selected agent's opens without a click.
        guard let merged = index([(ids: [scout, scoutAsk], pane: "far scout"), (ids: [builderOld, builder], pane: "far builder")], machine: b) else { report("the made-up merged list decodes", false, ""); return }
        model.takeIndex(merged)
        let followed = await until(10) { model.readerShowsFar && model.readerShownSession == scout }
        let farBox = model.readerColumnBox
        _ = await until(10) { farBox.phase == .ready }
        var turns = await drawn(farBox)
        report("once the list holds it, the Reader column opens it without a click: the lite page, on the session Herdr names, and the notice is gone",
               followed && !model.readerHasNoTranscript && farBox !== model.web.box(.reader) && farBox.webView.url?.lastPathComponent == "fixture-lite.html" && turns > 0,
               "session=\(model.readerShownSession ?? "-") page=\(farBox.webView.url?.lastPathComponent ?? "-") turns=\(turns) notice=\(model.readerHasNoTranscript)")

        // 3. An agent of this Mac: the embedded page again, the same view as before.
        let embedded = model.web.box(.reader)
        model.select(near); await wait(1.2)
        report("an agent of this Mac brings the embedded page back, the same view as before",
               !model.readerShowsFar && model.readerColumnBox === embedded && embedded.webView.url?.lastPathComponent == "fixture-reader.html" && model.noTranscriptMachine == nil,
               "far=\(model.readerShowsFar) page=\(embedded.webView.url?.lastPathComponent ?? "-") session=\(model.readerShownSession ?? "-")")

        // Its ask names a conversation the list does not hold while Herdr's session is listed: the row still opens, on that session, and the ask stays unread.
        if let scoutOnly = index([(ids: [scout], pane: "far scout"), (ids: [builderOld, builder], pane: "far builder")], machine: b) { model.takeIndex(scoutOnly) }
        model.openAsks.clearRead()
        model.sidebarOpenAgent(farAgent)
        let onHerdr = await until(10) { model.readerShowsFar && model.readerShownSession == scout }
        report("a far row whose ask the list does not hold opens the session Herdr names, and the ask stays unread",
               onHerdr && model.selectedRef == far && !model.openAsks.isRead(farAsk), "session=\(model.readerShownSession ?? "-") read=\(model.openAsks.isRead(farAsk))")
        model.takeIndex(merged)
        model.select(near); await wait(1.2)

        // An id both machines have (a transcript copied over and resumed there) that only the other machine's list holds: an agent of this Mac never opens that machine's, whose page would send there.
        let mine = ref(first, "w01:p2")
        model.openAsks.clearRead()
        if let own = model.fleet.agent(mine), let ownSession = own.sessionID, let ownAsk = model.openAsks.listed()[mine],
           let copied = index([(ids: [ownSession, ownAsk.session], pane: "copied over")], machine: b) {
            model.select(mine)
            let ownPinned = await until(10) { model.readerShownSession == ownSession && model.readerColumnBox.phase == .ready && !model.readerShowsFar }
            let ownShown = await shortenAddress(model, ownSession, until: until) && ownPinned
            model.takeIndex(copied)
            func noticed() -> Bool { !model.readerShowsFar && model.readerHasNoTranscript && model.readerSession(for: own) == nil }
            func state() -> String { "far=\(model.readerShowsFar) notice=\(model.readerHasNoTranscript) session=\(model.readerSession(for: own) ?? "-") shown=\(model.readerShownSession ?? "-")" }
            await wait(1.2)
            report("a conversation this Mac's agent shows, then listed for the other machine only, ends on the notice, and the far view never loads it",
                   ownShown && noticed() && farBox.shownSession != ownSession, "before=\(ownShown) far view=\(farBox.shownSession ?? "-") \(state())")
            model.select(near); await wait(1.2)
            model.select(mine, via: .quickSwitcher); await wait(1.2)
            report("an agent of this Mac whose id only the other machine's list holds has the notice, not that machine's conversation", noticed(), state())
            model.select(near); await wait(1.2)
            model.sidebarOpenAgent(own); await wait(1.2)
            report("and a click on its row, with an ask on that id, opens nothing of the other machine's and leaves the ask unread", noticed() && !model.openAsks.isRead(ownAsk), "\(state()) read=\(model.openAsks.isRead(ownAsk))")
            model.select(near); await wait(0.6)
            model.watchOn = true; await wait(0.8)
            for i in 0..<3 { model.watch.close(column: i) }
            model.toastText = nil
            model.select(mine, via: .quickSwitcher); await wait(0.8)
            report("and in Watch it gets no column, nor is the id offered for one",
                   model.watch.layout.openCount == 0 && model.toastText == "\(own.name) has no conversation in the reader" && !model.watchCandidates().contains(ownSession) && !model.watchCandidates().contains(ownAsk.session),
                   "columns=\(model.watch.layout.sessions) toast=\(model.toastText ?? "nil")")
            // The other machine's agent on that same id, chosen: the column is its conversation, so its header is that agent's and not this Mac's.
            _ = FleetCheck.call(second, "fake.set_session", ["pane_id": "w01:p3", "session": ownSession])
            let same = await until { model.fleet.agent(far3)?.sessionID == ownSession }
            model.select(far3, via: .quickSwitcher); await wait(1.2)
            let named = model.agent(forSession: ownSession)
            report("the other machine's agent on that id, chosen in Watch, has a column whose header names that agent and its machine, not this Mac's agent",
                   same && model.watch.layout.index(of: ownSession) != nil && named?.id == far3 && model.columnMachineChip(for: ownSession, agent: named) == b,
                   "same=\(same) columns=\(model.watch.layout.sessions) agent=\(named?.id.description ?? "-") chip=\(model.columnMachineChip(for: ownSession, agent: named) ?? "-")")
            report("and that column does not open on the reply of this Mac's ask", model.watch.openAskTurnID(ownAsk.session) == nil, "turn=\(model.watch.openAskTurnID(ownAsk.session) ?? "-")")
            await shot("far-same-id.png")
            _ = FleetCheck.call(second, "fake.set_session", ["pane_id": "w01:p3", "session": unlisted])
            _ = await until { model.fleet.agent(far3)?.sessionID == unlisted }
            model.watchOn = false; await wait(0.6)
        } else { report("an agent of this Mac has a session and an open ask to copy over", false, "session=\(model.fleet.agent(mine)?.sessionID ?? "-") ask=\(model.openAsks.listed()[mine]?.session ?? "-")") }
        model.openAsks.clearRead()
        model.takeIndex(merged)
        model.select(near); await wait(1.2)

        // 4. Watch: Cmd+J, Cmd+K, and a far agent the list does not have.
        model.watchOn = true; await wait(0.8)
        for i in 0..<3 { model.watch.close(column: i) }
        model.toastText = nil
        for _ in 0..<model.waitingTargets.count { model.toastText = nil; model.jumpToNextWaiting(); if model.selectedRef == far { break } }
        await wait(1.2)
        report("Cmd+J in Watch to the far agent opens its conversation in a column, the session its ask names, on the asking reply",
               model.selectedRef == far && model.watch.layout.index(of: scoutAsk) != nil && model.watch.openAskTurnID(scoutAsk) == farAsk.message && model.toastText == nil,
               "selected=\(model.selectedRef?.description ?? "-") columns=\(model.watch.layout.sessions) turn=\(model.watch.openAskTurnID(scoutAsk) ?? "-") toast=\(model.toastText ?? "nil")")
        report("the column's header names the far agent and its machine", model.agent(forSession: scoutAsk)?.id == far && model.columnMachineChip(for: scoutAsk, agent: model.agent(forSession: scoutAsk)) == b,
               "agent=\(model.agent(forSession: scoutAsk)?.id.description ?? "-")")
        model.select(far2, via: .quickSwitcher); await wait(1.2)
        report("Cmd+K in Watch on another far agent opens its conversation in a column too", model.watch.layout.index(of: builder) != nil && model.toastText == nil,
               "columns=\(model.watch.layout.sessions) toast=\(model.toastText ?? "nil")")
        let columns = model.watch.layout.sessions
        model.select(far3, via: .quickSwitcher); await wait(0.6)
        report("a far agent the list does not hold still gets the notice and no column", model.toastText == "No transcript from \(b) here yet" && model.watch.layout.sessions == columns,
               "toast=\(model.toastText ?? "nil") columns=\(model.watch.layout.sessions)")
        report("Watch's own choice of columns offers the far conversations the list holds and no other", model.watchCandidates().contains(builder) && !model.watchCandidates().contains(unlisted),
               "candidates=\(model.watchCandidates().count)")
        if let box = model.watch.boxes.values.first(where: { $0.shownSession == builder }) {
            _ = await until(10) { box.phase == .ready }
            turns = await drawn(box)
            report("the far column's page draws the conversation", turns > 0, "turns=\(turns)")
        } else { report("the far column's page draws the conversation", false, "boxes=\(model.watch.boxes.values.compactMap(\.shownSession))") }
        model.toastText = nil      // the last step's toast would show only where no web picture covers it
        await shot("far-watch.png")

        // 5. Watch off: the AGENTS row on the ask, then Cmd+K, in the Reader column.
        model.watchOn = false; await wait(0.8)
        model.sidebarOpenAgent(farAgent)
        let onAsk = await until(10) { model.readerShowsFar && model.readerShownSession == scoutAsk }
        report("a click on the far agent's row opens the asking conversation in the Reader column, and the ask is read",
               onAsk && !model.readerHasNoTranscript && model.openAsks.isRead(farAsk),
               "session=\(model.readerShownSession ?? "-") read=\(model.openAsks.isRead(farAsk))")
        await shot("far-reader.png")
        model.select(far2, via: .quickSwitcher)
        let second2 = await until(10) { model.readerShownSession == builder }
        report("Cmd+K then moves the Reader column to the other far conversation, in the same view", second2 && model.readerColumnBox === farBox, "session=\(model.readerShownSession ?? "-")")
        model.select(far3, via: .quickSwitcher); await wait(0.6)
        report("the far agent the list does not hold has the notice over the column", model.readerHasNoTranscript && model.noTranscriptMachine == b, "notice=\(model.noTranscriptMachine ?? "-")")
        await shot("far-notice.png", web: false)
        model.select(far2); await wait(1.0)
        model.web.onShowPane?(.reader, model.web.baseURL(.reader))
        report("a link from another pane into the reader shows in the embedded page, not the far view", !model.readerShowsFar && model.readerColumnBox === embedded, "far=\(model.readerShowsFar)")

        // 6. A column restored from a saved setup, with the id from before a /clear.
        model.watchOn = true; await wait(0.8)
        _ = model.watch.apply(WatchSetup(columns: [builderOld, nil, nil]))
        await wait(1.2)
        report("a restored column that holds the id from before a /clear has the far agent's name and machine",
               model.agent(forSession: builderOld)?.id == far2 && model.watchColumnLabel(builderOld) == farAgent2.name,
               "agent=\(model.agent(forSession: builderOld)?.id.description ?? "-") label=\(model.watchColumnLabel(builderOld))")

        // 7. The native reader on: it shows another machine's conversation read only, so those stay on the web page, which can send. A column made before the list was read changes over.
        model.watchOn = false; await wait(0.6)
        model.nativeReaderOn = true
        model.select(near); await wait(1.0)
        model.select(far2, via: .quickSwitcher)
        let onWeb = await until(10) { model.readerShowsFar && model.readerShownSession == builder }
        report("with the native reader on, a far conversation shows on the web page in the Reader column", onWeb, "far=\(model.readerShowsFar) session=\(model.readerShownSession ?? "-")")
        // A starred chip of this Mac, clicked over the far conversation: the native column comes back, and must not go to the far agent again.
        let chip = model.fleet.agent(ref(first, "w01:p2"))?.sessionID ?? "-"
        model.openStarred(chip); await wait(1.5)
        report("a starred chip of this Mac, clicked over a far conversation, stays shown", !model.readerShowsFar && model.nativeReader.session == chip && model.selectedRef == far2,
               "far=\(model.readerShowsFar) native=\(model.nativeReader.session ?? "-") chip=\(chip)")
        model.select(near); await wait(1.2)
        report("and this Mac's conversation is back on the native reader", !model.readerShowsFar && model.fleet.agent(near).flatMap { model.readerSession(for: $0) } == model.nativeReader.session,
               "far=\(model.readerShowsFar) native=\(model.nativeReader.session ?? "-")")
        if let empty = index([], machine: b) { model.takeIndex(empty) }
        model.watchOn = true; await wait(0.8)
        _ = model.watch.apply(WatchSetup(columns: [builder, nil, nil]))
        await wait(1.2)
        let wasNative = model.watch.hasNativePanes
        model.takeIndex(merged)
        await wait(1.5)
        report("a column restored before the list was read is a native one, and becomes a web column once the list says the conversation is another machine's",
               wasNative && !model.watch.hasNativePanes && model.watch.boxes.values.contains { $0.shownSession == builder },
               "wasNative=\(wasNative) native=\(model.watch.hasNativePanes) web=\(model.watch.boxes.values.compactMap(\.shownSession))")
        // Every column full of this Mac's conversations: a far one takes the place of a native column as a web one, and one of this Mac's takes it back as a native one.
        var locals: [String] = []
        for s in model.watchCandidates() where locals.count < 3 && model.farSessions.conversation(s) == nil && !locals.contains(s) { locals.append(s) }
        _ = model.watch.apply(WatchSetup(columns: locals))
        await wait(1.2)
        func kinds() -> [String] { model.watch.layout.slots.map { c in c.flatMap { model.watch.panes[$0.id] }.map { $0 is NativeColumnPane ? "native" : "web" } ?? "none" } }
        func shown() -> [String?] { model.watch.layout.slots.map { c in c.flatMap { model.watch.panes[$0.id]?.shownSession } } }
        let full = kinds()
        model.select(far2, via: .quickSwitcher); await wait(1.2)
        report("with the native reader on and every column full, Cmd+K on a far agent replaces a native column with a web one, the others untouched",
               locals.count == 3 && full == ["native", "native", "native"] && kinds() == ["web", "native", "native"] && shown() == [builder] + locals.dropFirst(),
               "before=\(full) after=\(kinds()) shown=\(shown())")
        for c in model.watch.layout.slots.dropFirst().compactMap({ $0 }) { model.watch.used(columnID: c.id) }
        if let back = locals.first { model.openStarred(back) }
        await wait(1.2)
        report("and a starred chip of this Mac that replaces the far column makes it a native one again", locals.count == 3 && kinds() == ["native", "native", "native"] && shown() == locals,
               "after=\(kinds()) shown=\(shown())")
        model.watchOn = false; await wait(0.5)
        model.nativeReaderOn = false
        model.watchOn = true; await wait(0.8)
        _ = model.watch.apply(WatchSetup(columns: [builderOld, nil, nil]))
        await wait(1.2)

        // 8. The machine goes down: the column stays and still says what it is and where it runs.
        _ = FleetCheck.call(second, "fake.quit")
        let down = await until(30) { model.fleet.takingPart.count == 1 }
        await wait(1.0)
        report("with the machine down the column is kept, named from the reader's list, with the machine's chip and no agent",
               down && model.watch.layout.index(of: builderOld) != nil && model.agent(forSession: builderOld) == nil && model.watchColumnLabel(builderOld) == "far builder" && model.columnMachineChip(for: builderOld, agent: nil) == b,
               "down=\(down) columns=\(model.watch.layout.sessions) label=\(model.watchColumnLabel(builderOld)) chip=\(model.columnMachineChip(for: builderOld, agent: nil) ?? "-")")
        await shot("far-down.png")
        // The same for an id this Mac's agent has too: it does not lend the column its name.
        if let ownSession = model.fleet.agent(mine)?.sessionID, let copied = index([(ids: [ownSession], pane: "copied over")], machine: b) {
            model.takeIndex(copied)
            _ = model.watch.apply(WatchSetup(columns: [ownSession, nil, nil]))
            await wait(1.2)
            let named = model.agent(forSession: ownSession)
            report("with the machine down, a column on an id both machines have is named from the reader's list too, with the machine's chip and no agent",
                   model.watch.layout.index(of: ownSession) != nil && named == nil && model.watchColumnLabel(ownSession) == "copied over" && model.columnMachineChip(for: ownSession, agent: named) == b,
                   "columns=\(model.watch.layout.sessions) agent=\(named?.id.description ?? "-") label=\(model.watchColumnLabel(ownSession)) chip=\(model.columnMachineChip(for: ownSession, agent: named) ?? "-")")
        } else { report("an agent of this Mac still has a session with the other machine down", false, "session=\(model.fleet.agent(mine)?.sessionID ?? "-")") }
    }
}
