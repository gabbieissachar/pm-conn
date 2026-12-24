// `--ui-check` steps for the key path (README "Stopping an agent"): a stop is a receipt before it is a request, the receipt stays pending until Herdr reports the agent's
// state moving, an agent that ignores the key ends unresolved, a refusal is a receipt that says why, and the harness decides the key. Fixture only: the stand-in Herdr's
// agents take `pane.send_keys` and its `fake.set_key_behavior` decides whether a stop key stops them.
//
//   CONN_UI_CHECK_ONLY=control ./run.sh --fixture --ui-check        the steps in one launch (also part of the full --ui-check, after the areas that count the stand-in's agents:
//                                                                   it adds agents of its own that the stand-in cannot take away, so name it last, or alone, in CONN_UI_CHECK_ONLY)
//   CONN_UI_CHECK_SHOT_DIR=DIR   writes the pictures of the sidebar with a pending, a resolved and an unresolved receipt (add --dark for the dark ones)
import SwiftUI
import ConnCore

@MainActor
enum ControlCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> [String: Any]? {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return nil }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5), reply["error"] == nil else { return nil }
        return reply
    }

    private static func sent(_ model: AppModel, _ pane: String) -> [String] {
        ((fake(model, "fake.dump", ["pane_id": pane])?["result"] as? [String: Any])?["sent"] as? [String]) ?? []
    }

    /// The menu-bar menu as pixels (light), the way `MenuBarCheck` draws it.
    static func shotMenu(_ model: AppModel, _ name: String) async {
        guard let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        let view = WaitingMenu(focus: model.focus, face: model.focus.face).environmentObject(model)
        guard let r = await FocusCheck.render(view, opaque: true), let data = r.rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: d).appendingPathComponent(name))
    }

    static func shot(_ name: String) async {
        if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent(name)) }
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP the key path (needs the stand-in Herdr: it takes pane.send_keys and decides what a key does)"); return }
        // Every wait here is for a state Herdr or a deadline brings about, and returns the moment it does, so its limit only matters when something is slow: it is 30 s and more because, on a machine
        // at a load average of 20 to 30 (this one, 2026-11-25, with other workers building), a full run failed four steps of this check in a row that had passed in the runs before it.
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        func settle(_ pane: String, _ state: AgentState) async { await until(30) { model.store.snapshot.agent(pane)?.state == state } }
        let saved = (writes: model.writesEnabled, timeout: model.controls.timeout, sidebar: model.sidebarVisible, mode: model.mode, selected: model.selectedRef)
        defer {
            if saved.writes { if !model.writesEnabled { model.enableWrites() } } else { model.disableWrites() }
            model.controls.timeout = saved.timeout; model.sidebarVisible = saved.sidebar; model.mode = saved.mode
        }
        model.sidebarVisible = true
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }
        if !model.writesEnabled { model.enableWrites() }

        // Agents of our own, so the stand-in's invented ones are left alone: one a stop key stops after 1.2 s, one that ignores it, a grok one (it stops on Ctrl+C), an idle one.
        let ids = (stops: "w90:p1", ignores: "w90:p2", grok: "w90:p3", idle: "w90:p4", late: "w90:p5")
        for (id, label, state, agent) in [(ids.stops, "builder", "working", "claude"), (ids.ignores, "stuck agent", "working", "claude"),
                                          (ids.grok, "grok worker", "working", "grok"), (ids.idle, "idle agent", "idle", "claude"), (ids.late, "slow agent", "working", "claude")] {
            _ = fake(model, "fake.add_pane", ["pane_id": id, "label": label, "state": state, "agent": agent, "workspace_id": "ws-" + id.replacingOccurrences(of: ":", with: "-")])
        }
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.stops, "behavior": "interrupts", "delay": 1.2])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.ignores, "behavior": "ignores"])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.grok, "behavior": "interrupts", "delay": 0.3, "stop_key": "ctrl+c"])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.late, "behavior": "interrupts", "delay": 6.0])
        await until(30) { [ids.stops, ids.ignores, ids.grok, ids.idle, ids.late].allSatisfy { model.store.snapshot.agent($0) != nil } }
        model.controls = ControlLedger()
        model.controls.timeout = 3
        // For the pictures only (a run with CONN_UI_CHECK_SHOT_DIR): the invented agents are put to idle and their asks marked read, so the rows these steps act on sit at the top
        // of the sidebar instead of below the fold. The stand-in is thrown away with the launch.
        let shooting = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] != nil
        if shooting {
            for a in model.store.snapshot.agents where !a.pane.hasPrefix("w9") { _ = fake(model, "fake.set_state", ["pane_id": a.pane, "state": "idle"]) }
            for ask in model.openAsks.listed().values { model.openAsks.markRead(ask) }
            await wait(1.0)
        }
        defer { if shooting { model.openAsks.clearRead() } }
        model.select(.local(ids.stops)); await wait(0.6)
        func agent(_ id: String) -> Agent? { model.snapshot.agent(id) }

        // 1. Where the stop control is offered.
        report("the stop control is offered on a working agent, never on an idle one",
               agent(ids.stops).map(model.canStop) == true && agent(ids.idle).map(model.canStop) == false,
               "working=\(agent(ids.stops).map(model.canStop) ?? false) idle=\(agent(ids.idle).map(model.canStop) ?? true)")
        model.disableWrites(); await wait(0.2)
        let offered = agent(ids.stops).map(model.canStop) ?? true
        model.enableWrites(); await wait(2.6)           // the toast "Sending to ... is on" is gone before the first picture
        report("with sending off for the session no row carries a stop control", !offered, "offeredWhileOff=\(offered)")

        // 1b. A message held when sending is turned off in its undo window is not sent: it goes back in the box and its banner clears.
        let heldText = "control check: held, then sending off"
        model.compose = heldText
        model.send()
        let heldFirst = model.held?.phase == .held && model.compose.isEmpty
        model.disableWrites()
        await until(30) { if case .failed = model.held?.phase { return true }; return false }
        let failedPhase = model.held?.phase
        let backInBox = model.compose == heldText
        let notSent = !sent(model, ids.stops).contains { $0.contains(heldText) }
        await until(30) { model.held == nil }
        report("a message held when sending is turned off is not sent, goes back in the box, and its banner clears",
               heldFirst && backInBox && notSent && model.held == nil,
               "heldFirst=\(heldFirst) phase=\(failedPhase.map { "\($0)" } ?? "-") compose=\(model.compose) notSent=\(notSent) heldNow=\(String(describing: model.held))")
        model.compose = ""
        model.enableWrites(); await wait(2.6)

        // 2. A receipt first, pending until Herdr's state moves, then resolved.
        let a = agent(ids.stops)!
        model.requestInterrupt(a)
        let first = model.controls.latest(for: a.id, now: Date())
        report("a stop is a receipt before it is a request: the receipt exists the moment of the click, pending, with its target and operation id",
               first?.isPending == true && first?.session == model.endpoint.session && first?.agent == a.id && first?.id.hasPrefix("ctl-") == true && first?.stateAtSubmit == .working,
               "status=\(String(describing: first?.status)) session=\(first?.session ?? "-") id=\(first?.id ?? "-")")
        report("while it waits the stop control is gone from that row (one control at a time)", agent(ids.stops).map(model.canStop) == false, "canStop=\(agent(ids.stops).map(model.canStop) ?? true)")
        await wait(0.5)
        let mid = model.controls.latest(for: a.id, now: Date())
        report("Herdr said ok to the send and the receipt still waits: delivery is not the result",
               mid?.status.isPending == true && sent(model, a.pane) == ["<esc>"] && model.snapshot.agent(a.id)?.state == .working,
               "status=\(String(describing: mid?.status)) sent=\(sent(model, a.pane)) state=\(model.snapshot.agent(a.id)?.state.label ?? "-")")
        await shot("control-1-pending.png")
        await until(30) { model.controls.latest(for: a.id, now: Date())?.status.isPending == false }
        let done = model.controls.latest(for: a.id, now: Date())
        var resolved = false
        if case .resolved(let o)? = done?.status { resolved = o.from == .working && o.to == .idle }
        report("then it resolves from Herdr's own state: was working, now idle", resolved && model.snapshot.agent(a.id)?.state == .idle, "status=\(String(describing: done?.status))")
        await shot("control-2-resolved.png")
        let line = done.map { ControlReceiptText.line(for: $0, now: Date()).title } ?? "-"
        report("the receipt's words say what Herdr reported", line == "Stopped: was working, now idle.", "title=\(line)")

        // 3. An agent that ignores the key: unresolved, not failed.
        let s = agent(ids.ignores)!
        model.requestInterrupt(s)
        await until(30) { model.controls.latest(for: s.id, now: Date())?.status.isPending == false }
        let ign = model.controls.latest(for: s.id, now: Date())
        var unresolved = false
        if case .unresolved(.stateUnchanged(.working), _)? = ign?.status { unresolved = true }
        report("an agent that ignores the key ends unresolved when the timeout passes (still working: Conn does not know what the key did), and the key was delivered",
               unresolved && sent(model, s.pane) == ["<esc>"], "status=\(String(describing: ign?.status)) sent=\(sent(model, s.pane))")
        model.select(s.id); await wait(0.3)
        await shot("control-3-unresolved.png")
        report("an unresolved receipt stays on the row until it is dismissed", model.controlReceipt(for: s.id, now: Date().addingTimeInterval(120))?.id == ign?.id, "")
        model.dismissControl(ign?.id ?? "")
        report("and Dismiss takes it away", model.controlReceipt(for: s.id, now: Date()) == nil, "")

        // 4. A late change resolves an unresolved control, marked late.
        let l = agent(ids.late)!
        model.requestInterrupt(l)
        await until(30) { if case .unresolved? = model.controls.latest(for: l.id, now: Date())?.status { return true } else { return false } }
        let wasUnresolved: Bool = { if case .unresolved? = model.controls.latest(for: l.id, now: Date())?.status { return true } else { return false } }()
        await until(30) { if case .resolved? = model.controls.latest(for: l.id, now: Date())?.status { return true } else { return false } }
        var late = false
        if case .resolved(let o)? = model.controls.latest(for: l.id, now: Date())?.status { late = o.from == .working && o.to == .idle && o.at > (model.controls.latest(for: l.id, now: Date())?.deadline ?? .distantFuture) }
        // The detail names the receipt as it ended: a full run on a heavily loaded Mac failed this step once with only "late=false", and nothing said whether the state, the direction or the time was wrong.
        let lateRecord = model.controls.latest(for: l.id, now: Date())
        report("an agent that stops after the deadline turns the unresolved receipt into a resolved one, marked late", wasUnresolved && late, "wasUnresolved=\(wasUnresolved) late=\(late) status=\(String(describing: lateRecord?.status)) deadline=\(String(describing: lateRecord?.deadline))")

        // 5. The harness decides the key.
        let g = agent(ids.grok)!
        model.requestInterrupt(g)
        await until(30) { model.controls.latest(for: g.id, now: Date())?.status.isPending == false }
        var grokResolved = false
        if case .resolved? = model.controls.latest(for: g.id, now: Date())?.status { grokResolved = true }
        report("a grok agent gets Ctrl+C, not Escape (its Escape only moves focus), and stops", grokResolved && sent(model, g.pane) == ["<ctrl+c>"], "sent=\(sent(model, g.pane)) status=\(String(describing: model.controls.latest(for: g.id, now: Date())?.status))")

        // 6. Refusals are receipts that say why, and nothing is sent.
        let i = agent(ids.idle)!
        model.requestInterrupt(i)
        let idleRefusal = model.controls.latest(for: i.id, now: Date())
        report("a stop for an idle agent is refused with a receipt that says so, and nothing is sent",
               idleRefusal?.status == .refused("This agent is idle, not working: there is nothing to stop.") && sent(model, i.pane).isEmpty, "status=\(String(describing: idleRefusal?.status)) sent=\(sent(model, i.pane))")
        _ = fake(model, "fake.set_state", ["pane_id": ids.idle, "state": "working"])
        _ = fake(model, "fake.set_harness", ["pane_id": ids.idle, "agent": "droid"])
        await until(30) { model.snapshot.agent(ids.idle)?.state == .working && model.snapshot.agent(ids.idle)?.harness == "droid" }
        model.requestInterrupt(model.snapshot.agent(ids.idle)!)
        let noKey = model.controls.latest(for: .local(ids.idle), now: Date())
        report("an agent whose harness has no verified key is refused with the reason, and nothing is sent",
               noKey?.status == .refused("Conn has no verified stop key for droid.") && sent(model, ids.idle).isEmpty, "status=\(String(describing: noKey?.status)) sent=\(sent(model, ids.idle))")
        model.disableWrites()
        model.requestInterrupt(model.snapshot.agent(ids.late) ?? l)
        let off = model.controls.latest(for: .local(ids.late), now: Date())
        model.enableWrites()
        var offRefused = false
        if case .refused(let why)? = off?.status { offRefused = why.hasPrefix("Sending to") && why.contains("is off") }
        report("with sending off a stop is refused before any request exists", offRefused && sent(model, ids.late).count <= 1, "status=\(String(describing: off?.status)) sent=\(sent(model, ids.late))")
        _ = fake(model, "fake.set_state", ["pane_id": ids.late, "state": "working"])

        // 7. The Agent view shows the receipt above the compose box and a stop button in the pane header.
        model.agentViewEnabled = true
        model.mode = .agent
        model.select(.local(ids.ignores))
        model.dismissControl(model.controls.latest(for: .local(ids.ignores), now: Date())?.id ?? "")
        await wait(0.4)
        model.requestInterrupt(model.snapshot.agent(ids.ignores)!)
        await wait(0.6)
        await shot("control-4-agent-view.png")
        model.mode = saved.mode
        report("the Agent view shows the selected agent's receipt", model.controls.latest(for: .local(ids.ignores), now: Date()) != nil, "")
        await until(30) { model.controls.latest(for: .local(ids.ignores), now: Date())?.status.isPending == false }
        await answerSteps(model: model, report: report, wait: wait, shooting: shooting)
        await confirmSteps(model: model, report: report, wait: wait, shooting: shooting)
    }

    /// The answer strip (A9): keys for an agent that needs the captain, through the same gate and the same receipt.
    private static let permissionPrompt = [
        "\u{25CF} Fetching the how-to page now.", "",
        "\u{256D}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{256E}",
        "\u{2502} Do you want to allow Claude to fetch this content?       \u{2502}",
        "\u{2502} \u{276F} 1. Yes                                              \u{2502}",
        "\u{2502}   2. Yes, and don't ask again for example.invalid     \u{2502}",
        "\u{2502}   3. No, and tell Claude what to do differently (esc) \u{2502}",
        "\u{2570}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{256F}",
    ]

    private static func answerSteps(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void, shooting: Bool) async {
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        let ids = (ask: "w91:p1", ignore: "w91:p2", overlay: "w91:p3", nav: "w91:p4", work: "w91:p5")
        for (id, label, state) in [(ids.ask, "needs an answer", "blocked"), (ids.ignore, "asks again", "blocked"), (ids.overlay, "prompt Herdr missed", "working"),
                                   (ids.nav, "menu agent", "blocked"), (ids.work, "busy agent", "working")] {
            _ = fake(model, "fake.add_pane", ["pane_id": id, "label": label, "state": state, "agent": "claude", "workspace_id": "ws-" + id.replacingOccurrences(of: ":", with: "-")])
        }
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.ask, "behavior": "interrupts", "delay": 1.5])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.ignore, "behavior": "ignores"])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.overlay, "behavior": "interrupts", "delay": 0.3, "prompt": true])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.nav, "behavior": "interrupts", "delay": 0.3])
        await until(30) { [ids.ask, ids.ignore, ids.overlay, ids.nav, ids.work].allSatisfy { model.store.snapshot.agent($0) != nil } }
        func agent(_ id: String) -> Agent? { model.snapshot.agent(id) }
        func status(_ id: String) -> ControlRecord.Status? { model.controls.latest(for: .local(id), now: Date())?.status }
        func resolved(_ id: String) -> ControlRecord.Observation? { if case .resolved(let o)? = status(id) { return o } else { return nil } }
        if model.writesEnabled == false { model.enableWrites() }
        model.controls.timeout = nil
        model.select(.local(ids.ask)); await wait(0.6)

        // 1. Who is offered the strip.
        let a = agent(ids.ask)!
        report("the answer strip is offered for an agent that needs you, not for a working one, and is locked with sending off",
               model.showsAnswerStrip(a) && model.canAnswer(a) && !model.showsAnswerStrip(agent(ids.work)!),
               "blocked=\(model.showsAnswerStrip(a)) canAnswer=\(model.canAnswer(a)) working=\(model.showsAnswerStrip(agent(ids.work)!))")
        model.disableWrites(); await wait(0.2)
        let lockedOff = !model.canAnswer(agent(ids.ask)!) && model.showsAnswerStrip(agent(ids.ask)!)
        model.requestKey(.enter, for: agent(ids.ask)!)
        let offReceipt = model.controls.latest(for: .local(ids.ask), now: Date())?.status
        model.enableWrites(); await wait(2.6)
        var offRefused = false
        if case .refused(let why)? = offReceipt { offRefused = why.hasPrefix("Sending to") && why.contains("is off") }
        report("with sending off the keys are locked, and a key asked for anyway is refused before any request exists", lockedOff && offRefused && sent(model, ids.ask).isEmpty, "locked=\(lockedOff) status=\(String(describing: offReceipt)) sent=\(sent(model, ids.ask))")
        model.privacy = true; await wait(0.2)
        let hiddenLocked = !model.canAnswer(agent(ids.ask)!)
        model.privacy = false; await wait(0.2)
        report("in Privacy mode, where the screen is hidden, the keys are locked", hiddenLocked, "locked=\(hiddenLocked)")
        model.requestKey(.enter, for: agent(ids.work)!)
        let busy = model.controls.latest(for: .local(ids.work), now: Date())?.status
        report("a key for a working agent is refused with a receipt that says it is not waiting on you, and nothing is sent",
               busy == .refused("This agent is working, not waiting on you: the answer keys are for an agent that needs you.") && sent(model, ids.work).isEmpty, "status=\(String(describing: busy)) sent=\(sent(model, ids.work))")
        for r in model.controls.records { model.dismissControl(r.id) }
        await wait(0.3)
        await shot("control-5-strip-sidebar.png")

        // 2. An answer: a receipt first, pending until Herdr says the agent moved on.
        model.requestKey(.one, for: agent(ids.ask)!)
        let rec = model.controls.latest(for: .local(ids.ask), now: Date())
        report("an answer is a receipt before it is a request: pending, naming the operation and the agent's state when it was sent",
               rec?.isPending == true && rec?.operation == .key(.one) && rec?.stateAtSubmit == .blocked && rec?.deadline.timeIntervalSince(rec?.submittedAt ?? .distantPast) == 8,
               "status=\(String(describing: rec?.status)) op=\(String(describing: rec?.operation))")
        await wait(0.5)
        report("Herdr took the key and the receipt still waits: the agent has not moved on yet",
               model.controls.pending(for: .local(ids.ask)) != nil && sent(model, ids.ask) == ["<1>"] && model.snapshot.agent(ids.ask)?.state == .blocked, "sent=\(sent(model, ids.ask)) state=\(model.snapshot.agent(ids.ask)?.state.label ?? "-")")
        model.requestKey(.enter, for: agent(ids.ask)!)
        report("a second answer is refused while one waits and the waiting receipt stays on the row", model.controls.latest(for: .local(ids.ask), now: Date())?.isPending == true && sent(model, ids.ask) == ["<1>"], "sent=\(sent(model, ids.ask))")
        model.requestKey(.down, for: agent(ids.ask)!)
        await wait(0.4)
        report("a key that only moves the selection is allowed meanwhile", sent(model, ids.ask) == ["<1>", "<down>"], "sent=\(sent(model, ids.ask))")
        await shot("control-6-answer-pending.png")
        await until(30) { resolved(ids.ask) != nil }
        let o = resolved(ids.ask)
        report("then it resolves from Herdr's own state: was blocked, now working", o?.from == .blocked && o?.to == .working && model.controls.pending(for: .local(ids.ask)) == nil, "status=\(String(describing: status(ids.ask)))")
        let words = model.controls.latest(for: .local(ids.ask), now: Date()).map { ControlReceiptText.line(for: $0, now: Date()).title } ?? "-"
        report("and the receipt says what Herdr reported", words == "Answered: was waiting on you, now working.", "title=\(words)")

        // 3. A selection key is sent, final, and claims nothing.
        model.select(.local(ids.nav)); await wait(0.4)
        model.requestKey(.down, for: agent(ids.nav)!)
        await wait(0.5)
        var final = false
        if case .sent? = status(ids.nav) { final = true }
        report("a key that only moves the selection ends as sent (final, no state change to wait for) and leaves the agent needing you", final && agent(ids.nav)?.state == .blocked && model.controls.pending(for: .local(ids.nav)) == nil && sent(model, ids.nav) == ["<down>"],
               "status=\(String(describing: status(ids.nav))) sent=\(sent(model, ids.nav))")

        // 4. A prompt that asks again: unresolved, and the strip is free again.
        model.controls.timeout = 3
        model.select(.local(ids.ignore)); await wait(0.4)
        model.requestKey(.enter, for: agent(ids.ignore)!)
        await until(30) { model.controls.latest(for: .local(ids.ignore), now: Date())?.isPending == false }
        var unresolved = false
        if case .unresolved(.stateUnchanged(.blocked), _)? = status(ids.ignore) { unresolved = true }
        let again = model.controls.latest(for: .local(ids.ignore), now: Date()).map { ControlReceiptText.line(for: $0, now: Date()).detail ?? "" } ?? ""
        report("an answer that changes nothing ends unresolved (still needs you) and says it may be asking again; the strip is free for the next key",
               unresolved && again.contains("It may be asking again.") && model.controls.pending(for: .local(ids.ignore)) == nil && model.canAnswer(agent(ids.ignore)!), "status=\(String(describing: status(ids.ignore))) detail=\(again)")
        await shot("control-7-asks-again.png")
        model.dismissControl(model.controls.latest(for: .local(ids.ignore), now: Date())?.id ?? "")

        // 5. The prompt Herdr did not call blocked: Conn read it off the screen, the answer clears it, and that resolves the receipt.
        model.controls.timeout = nil
        _ = fake(model, "fake.set_screen", ["pane_id": ids.overlay, "lines": permissionPrompt])
        model.promptWatch.refresh(model.store.snapshot)
        await until(30) { model.snapshot.agent(ids.overlay)?.state == .blocked }
        let shown = model.snapshot.agent(ids.overlay)?.state == .blocked && model.store.snapshot.agent(ids.overlay)?.state == .working
        report("a permission prompt Herdr did not call blocked shows as needing you and is offered the strip", shown && model.showsAnswerStrip(agent(ids.overlay)!),
               "shown=\(model.snapshot.agent(ids.overlay)?.state.label ?? "-") herdr=\(model.store.snapshot.agent(ids.overlay)?.state.label ?? "-")")
        model.select(.local(ids.overlay)); await wait(0.4)
        model.requestKey(.one, for: agent(ids.overlay)!)
        await until(40) { resolved(ids.overlay) != nil }
        let p = resolved(ids.overlay)
        report("answering it clears the prompt on the screen, the check looks again at once, and the receipt resolves: was blocked, now working",
               p?.from == .blocked && p?.to == .working && sent(model, ids.overlay) == ["<1>"], "status=\(String(describing: status(ids.overlay))) sent=\(sent(model, ids.overlay))")

        // 6. The Agent view: the strip in one row above the compose box, with the receipt under it.
        model.agentViewEnabled = true
        model.mode = .agent
        model.select(.local(ids.ignore)); await wait(0.6)
        await shot("control-8-strip-agent-view.png")
        model.mode = .herdr
        model.dismissControl(model.controls.latest(for: .local(ids.ask), now: Date())?.id ?? "")
    }

    /// Asking before a stop (ROADMAP L1): the sentence about discarding work, Cancel sending nothing, the menu-bar stop, Devin's armed second press, and a receipt that survives a relaunch.
    private static func confirmSteps(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void, shooting: Bool) async {
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        let ids = (confirm: "w92:p1", menu: "w92:p2", devin: "w92:p3", nokey: "w92:p4", silent: "w92:p5", relaunch: "w92:p6", stale: "w92:p7")
        for (id, label, harness) in [(ids.confirm, "confirm agent", "claude"), (ids.menu, "menu agent", "claude"), (ids.devin, "devin worker", "devin"), (ids.nokey, "no key agent", "droid"),
                                     (ids.silent, "silent devin", "devin"), (ids.relaunch, "relaunch agent", "claude"), (ids.stale, "stale question agent", "claude")] {
            _ = fake(model, "fake.add_pane", ["pane_id": id, "label": label, "state": "working", "agent": harness, "workspace_id": "ws-" + id.replacingOccurrences(of: ":", with: "-")])
        }
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.confirm, "behavior": "interrupts", "delay": 0.6])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.menu, "behavior": "interrupts", "delay": 0.6])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.devin, "behavior": "interrupts", "delay": 0.5, "devin": true])
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.silent, "behavior": "ignores"])          // harness devin, but its screen never shows the signal
        _ = fake(model, "fake.set_key_behavior", ["pane_id": ids.relaunch, "behavior": "ignores"])
        await until(30) { [ids.confirm, ids.menu, ids.devin, ids.nokey, ids.silent, ids.relaunch, ids.stale].allSatisfy { model.store.snapshot.agent($0) != nil } }
        func agent(_ id: String) -> Agent? { model.snapshot.agent(id) }
        func status(_ id: String) -> ControlRecord.Status? { model.controls.latest(for: .local(id), now: Date())?.status }
        if !model.writesEnabled { model.enableWrites() }
        model.controls = ControlLedger()
        model.controls.timeout = nil
        model.select(AgentRef.local(ids.confirm)); await wait(0.5)

        // 1. The question comes first, and Cancel sends nothing.
        model.askToStop(agent(ids.confirm)!)
        await wait(0.9)
        let words = model.stopConfirmation(for: agent(ids.confirm)!)
        let onScreen = Capture.mainWindow()?.attachedSheet != nil
        report("a stop asks first: the dialog is on screen for that agent and nothing has been sent or recorded",
               model.showStopConfirm && onScreen && model.pendingStop?.id == AgentRef.local(ids.confirm) && sent(model, ids.confirm).isEmpty && model.controls.latest(for: AgentRef.local(ids.confirm), now: Date()) == nil,
               "dialog=\(model.showStopConfirm) sheet=\(onScreen) pending=\(model.pendingStop?.id.pane ?? "-") sent=\(sent(model, ids.confirm))")
        report("the question says stopping can discard work in progress, names the key and who says whether it worked",
               words.title == "Stop confirm agent?" && words.message.contains("Stopping can discard work in progress.") && words.message.contains("Conn will press Esc in this agent's pane.")
                   && words.message.contains("Herdr's own state will say whether it stopped."), "title=\(words.title) message=\(words.message)")
        model.cancelStop()
        await wait(0.9)
        report("Cancel closes the dialog and sends nothing", !model.showStopConfirm && Capture.mainWindow()?.attachedSheet == nil && model.pendingStop == nil && sent(model, ids.confirm).isEmpty && model.controls.latest(for: AgentRef.local(ids.confirm), now: Date()) == nil,
               "dialog=\(model.showStopConfirm) sheet=\(Capture.mainWindow()?.attachedSheet != nil) sent=\(sent(model, ids.confirm))")
        model.askToStop(agent(ids.confirm)!)
        model.confirmStop()
        let made = model.controls.latest(for: AgentRef.local(ids.confirm), now: Date())
        report("Stop in the dialog is the one stop: a receipt now, one Escape sent, the dialog gone", made?.isPending == true && !model.showStopConfirm && model.pendingStop == nil, "status=\(String(describing: made?.status))")
        await until(30) { if case .resolved? = status(ids.confirm) { return true } else { return false } }
        var stopped = false
        if case .resolved(let o)? = status(ids.confirm) { stopped = o.from == .working && o.to == .idle }
        report("and it resolves from Herdr's own state as before, after exactly one Escape", stopped && sent(model, ids.confirm) == ["<esc>"], "status=\(String(describing: status(ids.confirm))) sent=\(sent(model, ids.confirm))")

        // 2. Cases where no question is asked.
        model.askToStop(agent(ids.nokey)!)
        report("an agent whose harness has no verified key is not asked about: the gate refuses at once and the receipt says why",
               !model.showStopConfirm && status(ids.nokey) == .refused("Conn has no verified stop key for droid.") && sent(model, ids.nokey).isEmpty, "status=\(String(describing: status(ids.nokey)))")
        model.disableWrites(); await wait(0.2)
        model.askToStop(agent(ids.menu)!)
        let askedOff = model.showStopConfirm
        model.enableWrites(); await wait(2.6)
        report("with sending off a stop asks nothing and sends nothing", !askedOff && sent(model, ids.menu).isEmpty, "asked=\(askedOff)")
        model.privacy = true
        let hidden = model.stopConfirmation(for: agent(ids.menu)!).title
        model.privacy = false
        report("in Privacy mode the question does not name the agent", hidden == "Stop this agent?", "title=\(hidden)")

        // 3. The menu bar: a Working section with a two-step stop.
        let listed = model.menuStoppable.map(\.pane)
        report("the menu-bar menu lists working agents that can be stopped, and none that are idle or whose stop is waiting",
               listed.contains(ids.menu) && !listed.contains(ids.confirm) && model.menuStoppable.allSatisfy { $0.state == .working }, "listed=\(listed.prefix(6))")
        await shotMenu(model, "control-9a-menu-working.png")
        model.disableWrites(); await wait(0.2)
        let listedOff = model.menuStoppable.isEmpty
        model.enableWrites(); await wait(2.6)
        report("with sending off the menu lists nothing to stop", listedOff, "")
        model.askToStopFromMenu(agent(ids.menu)!)
        let menuWords = model.stopConfirmation(for: agent(ids.menu)!)
        report("a first click in the menu only asks: the row is marked for confirmation with the same sentence, and nothing is sent",
               model.menuStopConfirming == AgentRef.local(ids.menu) && menuWords.message.hasPrefix("Stopping can discard work in progress.") && sent(model, ids.menu).isEmpty && !model.showStopConfirm,
               "confirming=\(model.menuStopConfirming?.pane ?? "-") sent=\(sent(model, ids.menu))")
        // The picture: the confirmation drawn inline under the first row the menu lists (the row this step acts on may sit below the five the menu shows).
        if let first = model.menuStoppable.first, first.pane != ids.menu {
            model.cancelMenuStop(); model.askToStopFromMenu(first)
            await shotMenu(model, "control-9b-menu-confirming.png")
            model.cancelMenuStop(); model.askToStopFromMenu(agent(ids.menu)!)
        } else {
            await shotMenu(model, "control-9b-menu-confirming.png")
        }
        model.cancelMenuStop()
        report("Cancel in the menu clears it and sends nothing", model.menuStopConfirming == nil && sent(model, ids.menu).isEmpty, "")
        model.askToStopFromMenu(agent(ids.menu)!)
        model.confirmMenuStop()
        report("the second click is the stop: a receipt, and the agent stays in the menu while its stop waits, so the receipt stays there",
               model.menuStopConfirming == nil && model.controls.pending(for: AgentRef.local(ids.menu)) != nil && model.menuStoppable.map(\.pane).contains(ids.menu) && !model.canStop(agent(ids.menu)!), "pending=\(model.controls.pending(for: AgentRef.local(ids.menu)) != nil)")
        await until(30) { if case .resolved? = status(ids.menu) { return true } else { return false } }
        await wait(0.4)
        report("once it has stopped it leaves the menu", sent(model, ids.menu) == ["<esc>"] && !model.menuStoppable.map(\.pane).contains(ids.menu), "sent=\(sent(model, ids.menu))")

        // 4. Devin: the second Escape only after the screen shows "esc again to interrupt".
        model.askToStop(agent(ids.devin)!)
        report("Devin's question says Conn reads the screen and presses again only if the agent is running", model.pendingStop?.id == AgentRef.local(ids.devin) && model.stopConfirmation(for: agent(ids.devin)!).message.contains("read its screen"), "")
        model.confirmStop()
        await until(40) { if case .resolved? = status(ids.devin) { return true } else { return false } }
        var devinStopped = false
        if case .resolved(let o)? = status(ids.devin) { devinStopped = o.from == .working && o.to == .idle }
        report("Devin gets two Escapes (the second after its screen showed the signal) and resolves from Herdr's state", devinStopped && sent(model, ids.devin) == ["<esc>", "<esc>"], "sent=\(sent(model, ids.devin)) status=\(String(describing: status(ids.devin)))")
        model.controls.timeout = 6
        model.askToStop(agent(ids.silent)!)
        model.confirmStop()
        await until(40) { model.controls.latest(for: AgentRef.local(ids.silent), now: Date())?.isPending == false }
        let noTurn = model.controls.latest(for: AgentRef.local(ids.silent), now: Date()).map { ControlReceiptText.line(for: $0, now: Date()) }
        report("a Devin whose screen never shows the signal gets one Escape only, and the receipt says no running turn showed",
               sent(model, ids.silent) == ["<esc>"] && noTurn?.title == "Not confirmed: no running turn showed." && noTurn?.tone == .caution, "sent=\(sent(model, ids.silent)) title=\(noTurn?.title ?? "-")")
        model.select(AgentRef.local(ids.silent)); await wait(0.4)
        await shot("control-10-no-running-turn.png")

        // 4b. A question that is no longer true goes away: the agent stopped on its own while it was being asked about.
        model.askToStop(agent(ids.stale)!)
        await wait(0.6)
        let asked = model.showStopConfirm && model.pendingStop?.id == AgentRef.local(ids.stale)
        _ = fake(model, "fake.set_state", ["pane_id": ids.stale, "state": "idle"])
        await until(30) { !model.showStopConfirm }
        report("a stop question whose agent stopped by itself goes away, and nothing is sent", asked && !model.showStopConfirm && model.pendingStop == nil && sent(model, ids.stale).isEmpty,
               "asked=\(asked) dialog=\(model.showStopConfirm) pending=\(model.pendingStop?.id.pane ?? "-") sent=\(sent(model, ids.stale))")
        _ = fake(model, "fake.set_state", ["pane_id": ids.stale, "state": "working"])
        await until(30) { model.snapshot.agent(ids.stale)?.state == .working }
        model.askToStopFromMenu(agent(ids.stale)!)
        let menuAsked = model.menuStopConfirming == AgentRef.local(ids.stale)
        _ = fake(model, "fake.set_state", ["pane_id": ids.stale, "state": "idle"])
        await until(30) { model.menuStopConfirming == nil }
        let clearedWhileIdle = model.menuStopConfirming == nil
        _ = fake(model, "fake.set_state", ["pane_id": ids.stale, "state": "working"])
        await until(30) { model.snapshot.agent(ids.stale)?.state == .working }
        await wait(0.6)
        report("the menu's question goes away when its agent stops, and does not come back pre-armed when the agent works again",
               menuAsked && clearedWhileIdle && model.menuStopConfirming == nil && sent(model, ids.stale).isEmpty, "asked=\(menuAsked) cleared=\(clearedWhileIdle) now=\(model.menuStopConfirming?.pane ?? "-") sent=\(sent(model, ids.stale))")

        // 5. A relaunch: what was waiting comes back unresolved, a receipt for another agent in that pane is hidden.
        model.controls.timeout = nil
        model.controls = ControlLedger()
        model.askToStop(agent(ids.relaunch)!)
        model.confirmStop()
        await wait(0.6)
        let waiting = model.controls.pending(for: AgentRef.local(ids.relaunch)) != nil
        // The new run: exactly what AppModel.init does with what the old one saved.
        model.controls = model.controlReceipts.load(session: model.endpoint.session, now: Date())
        model.controlObserve()
        await wait(0.4)
        let back = model.controls.latest(for: AgentRef.local(ids.relaunch), now: Date())
        let backLine = back.map { ControlReceiptText.line(for: $0, now: Date()) }
        report("a stop that was waiting when Conn closed comes back as a receipt that says Conn was closed before Herdr answered, never as a result",
               waiting && back?.status.isPending == false && backLine?.title == "Not confirmed: Conn was closed before Herdr answered." && backLine?.canDismiss == true,
               "waiting=\(waiting) title=\(backLine?.title ?? "-") status=\(String(describing: back?.status))")
        model.select(AgentRef.local(ids.relaunch)); await wait(0.5)
        await shot("control-11-after-relaunch.png")
        report("and it stays on the row until it is dismissed", model.controlReceipt(for: AgentRef.local(ids.relaunch), now: Date().addingTimeInterval(120)) != nil, "")
        _ = fake(model, "fake.set_harness", ["pane_id": ids.relaunch, "agent": "codex"])
        await until(30) { model.snapshot.agent(ids.relaunch)?.harness == "codex" }
        model.controls = model.controlReceipts.load(session: model.endpoint.session, now: Date())
        model.controlObserve()
        await wait(0.3)
        report("a receipt for a pane that now holds another agent (a different harness) is hidden once Herdr is read", model.controls.latest(for: AgentRef.local(ids.relaunch), now: Date()) == nil && !model.controls.hasRecords(for: AgentRef.local(ids.relaunch)),
               "hasRecords=\(model.controls.hasRecords(for: AgentRef.local(ids.relaunch)))")
        model.controls = ControlLedger()
    }
}
