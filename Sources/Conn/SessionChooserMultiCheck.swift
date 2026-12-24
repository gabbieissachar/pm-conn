// `--ui-check` steps for several sessions of this Mac at once (multi-machine slice H3d; README "Choosing the Herdr session"), run at the end of the `session-chooser` group against the same
// stand-ins (`fake`, `fake-b` and the stopped `idle`).
//
// What it proves: a tick loads a session as a machine of its own while the chooser stays open, and saves the pair; its rows carry its name and are observe only; an untick unloads it, also
// with one of its agents selected; a click on a ticked session swaps it with the shown one; a stopped session cannot be ticked; a relaunch's rule loads what was ticked and nothing else; a
// ticked session that is stopped or gone stays in the list and can be unticked. The press on a box is SwiftUI's own, so the steps call what it calls (`setSessionTicked`).
import SwiftUI
import ConnCore

@MainActor
enum SessionChooserMultiCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn, model.sessionPhase == .connected, model.endpoint.session == "fake", model.machines.count == 1 else {
            print("ui-check: SKIP session chooser, several sessions (needs the stand-in Herdr on its session fake and no other machine)"); return
        }
        let defaults = AppModel.defaults
        let key = model.sessionMemoryKey
        let originalMemory = defaults.object(forKey: key)
        let originalLister = model.sessionLister
        let originalMode = model.mode, originalAppearance = model.appearance, originalAgentView = model.agentViewEnabled
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        let fakeAgents = model.snapshot.agents.count
        func until(_ timeout: Double = 15, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func memory() -> [String] { SessionMemory.load(from: defaults, key: key) }
        func popoverOpen() -> Bool { NSApp.windows.contains { $0.className.contains("Popover") && $0.contentView != nil } }
        func second() -> Machine? { model.machines.count == 2 ? model.machines[1] : nil }
        func bothUp(_ secondAgents: Int) async -> Bool { await until { model.store.link == .live && model.fleet.takingPart.count == 2 && second()?.shownSnapshot.agents.count == secondAgents } }
        func rows(_ names: [(String, Bool)]) -> SessionListing { .sessions(HerdrSessions.ordered(names.map { HerdrSessionInfo(name: $0.0, running: $0.1) })) }
        let all = rows([("fake", true), ("fake-b", true), ("idle", false)])
        /// The launch rule from the state of a launch that has no session, with `remembered` saved.
        func launch(_ remembered: [String], _ listing: SessionListing) async {
            _ = await until { !model.sessionListLoading }
            model.letGoOfSession()
            SessionMemory.save(remembered, to: defaults, key: key)
            model.sessionLister = { _ in listing }
            model.resolveSession()
            _ = await until { model.sessionPhase != .resolving }
            _ = await until { model.store.link == .live }
        }
        /// The window and the chooser's own view, light and dark (a popover is a window of its own, which a window picture does not show).
        func pictures(_ name: String) async {
            guard let dir = shots else { return }
            for (look, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                model.appearance = scheme; model.toastText = nil; model.toastDetail = nil
                await wait(0.8)
                await Capture.window(to: dir.appendingPathComponent("sessions-\(name)-\(look).png"), webSnapshots: false)
                await SessionChooserCheck.picture(of: model, to: dir.appendingPathComponent("sessions-\(name)-chooser-\(look).png"), wait: wait)
            }
            model.appearance = originalAppearance
        }

        SessionMemory.save([], to: defaults, key: key)
        let farChoice = MachineID("fake-b")!
        SendingMemory.forget(farChoice, in: defaults, key: model.sendingMemoryKey)      // an earlier run may have left a choice
        model.refreshSessionList()
        _ = await until { !model.sessionListLoading && model.sessionRows.count == 3 }
        report("session chooser: with nothing ticked there is one machine and no machine shows", model.machines.count == 1 && model.tickedSessions.isEmpty && !model.presentation().showsChrome, "machines=\(model.machines.map(\.id.rawValue))")

        // A tick, with the chooser open.
        model.sessionChooserShown = true
        await wait(1.2)
        let openedBefore = popoverOpen()
        let storeBefore = model.store
        model.setSessionTicked("fake-b", true)
        let up = await bothUp(6)
        await wait(1.2)
        report("session chooser: a tick loads that session as a machine of its own, beside the one shown, which goes on unbroken",
               up && model.fleetNoun == "sessions" && model.presentation().spacesCount(workspaces: { model.machine($0)?.shownSnapshot.workspaces ?? [] }, noun: model.fleetNoun).hasSuffix("2 sessions")
                   && model.tickedSessions == ["fake-b"] && second()?.kind == .local && second()?.label == "fake-b" && second()?.order == 1 && model.endpoint.session == "fake" && model.store === storeBefore,
               "up=\(up) ticked=\(model.tickedSessions) machines=\(model.machines.map { "\($0.id.rawValue):\($0.order)" }) shown=\(model.endpoint.session)")
        report("session chooser: the popover stays open while the status bar gains the second machine", openedBefore && popoverOpen() && model.sessionChooserShown, "before=\(openedBefore) after=\(popoverOpen()) flag=\(model.sessionChooserShown)")
        model.sessionChooserShown = false
        report("session chooser: the tick is saved after the session shown", memory() == ["fake", "fake-b"], "saved=\(memory())")
        let secondID = second()?.id
        let ticked = model.presentation().agentRows().filter { $0.agent.machine == secondID }
        report("session chooser: the ticked session's rows carry its name, and Conn does not write to them",
               ticked.count == 6 && ticked.allSatisfy { $0.chip == "fake-b" && !model.writesEnabled(for: $0.agent.id) }, "rows=\(ticked.count) chips=\(Set(ticked.compactMap(\.chip)))")
        let workingThere = Set((second()?.shownSnapshot.agents ?? []).filter { $0.state == .working && $0.sessionID != nil }.map(\.id))
        let watchedThere = Set(model.agentsWithWatchedLogs.filter { $0.machine == secondID }.map(\.id))
        report("session chooser: the session logs of a ticked session's working agents are watched, so a busy one does not read quiet", !workingThere.isEmpty && watchedThere == workingThere,
               "working=\(workingThere.count) watched=\(watchedThere.count)")
        await pictures("two")

        // What a ticked session has of its own (the sending switch, its conversations), and what an untick takes back.
        if let far = second(), let asked = ticked.first(where: { $0.agent.sessionID != nil })?.agent ?? ticked.first?.agent {
            model.select(asked.id)
            await wait(0.5)
            report("session chooser: an agent of a ticked session is not on another computer, so its conversation opens as this Mac's do",
                   !model.isOnAnotherMachine(asked) && model.noTranscriptMachine == nil && asked.sessionID.map { model.readerSession(for: asked) == $0 } != false,
                   "session=\(asked.sessionID ?? "-") reader=\(model.readerSession(for: asked) ?? "-") notice=\(model.noTranscriptMachine ?? "-")")
            let shownWas = model.writesEnabled
            let named = model.sendingName(far.id) == "session fake-b" && model.machineName(far.id) == "fake-b"
            model.enableWrites(far.id)
            report("session chooser: a ticked session has a sending switch of its own, named by its session", named && far.sendingOn && model.writesEnabled == shownWas,
                   "name=\(model.sendingName(far.id)) ticked=\(far.sendingOn) shown=\(model.writesEnabled)")
            // A receipt and a message still held, both for the ticked session's pane, then the untick.
            let text = "chooser check: held for a ticked session"
            model.requestInterrupt(asked)
            let receipt = model.controlReceipt(for: asked.id) != nil
            model.compose = text
            model.send()
            let holding = model.config.holdSeconds > 0 && model.held?.phase == .held
            model.setSessionTicked("fake-b", false)
            await wait(Double(model.config.holdSeconds) + 1)
            report("session chooser: an untick puts a message held for that session back in the box and drops its receipts, and nothing is typed",
                   receipt && holding && model.held == nil && model.compose.hasPrefix(text) && model.controlReceipt(for: asked.id) == nil
                       && !FleetSendingCheck.typed(far, asked.pane).contains { $0.contains(text) },
                   "receipt=\(receipt) holding=\(holding) held=\(String(describing: model.held?.phase)) compose=\(model.compose) typed=\(FleetSendingCheck.typed(far, asked.pane))")
            model.compose = ""
            model.setSessionTicked("fake-b", true)
            _ = await bothUp(6)
            report("session chooser: ticked again, the sending turned on for that session is on again", second()?.sendingOn == true, "on=\(String(describing: second()?.sendingOn))")
            if let m = second() { model.disableWrites(m.id) }
        } else {
            report("session chooser: an agent of a ticked session is not on another computer, so its conversation opens as this Mac's do", false, "no ticked session or no agent in it")
        }

        // Untick with one of its agents on screen.
        model.agentViewEnabled = true; model.mode = .agent
        if let a = ticked.first?.agent { model.select(a.id) }
        await wait(1.0)
        let onSecond = model.selectedRef?.machine == secondID && model.paneSlotMachine[.primary] == secondID
        model.setSessionTicked("fake-b", false)
        await wait(1.0)
        report("session chooser: an untick unloads it, and a selection and pane on one of its agents move back to the session shown",
               onSecond && model.machines.count == 1 && model.selectedRef.map { $0.machine == model.primaryMachineID } == true && (model.paneSlotMachine[.primary] ?? model.primaryMachineID) == model.primaryMachineID
                   && memory() == ["fake"] && !model.presentation().showsChrome,
               "onSecond=\(onSecond) machines=\(model.machines.count) selected=\(model.selectedRef?.description ?? "-") saved=\(memory())")

        // What cannot be ticked or unticked.
        model.setSessionTicked("fake-b", true); _ = await bothUp(6)
        model.toastText = nil
        model.setSessionTicked("idle", true)
        let stoppedToast = model.toastText ?? ""
        model.setSessionTicked("fake", false)
        report("session chooser: a stopped session cannot be ticked, and the one shown cannot be unticked",
               model.tickedSessions == ["fake-b"] && model.endpoint.session == "fake" && stoppedToast.contains("not running") && memory() == ["fake", "fake-b"], "ticked=\(model.tickedSessions) toast=\(stoppedToast)")
        let picked = model.chooseSession("fake")
        report("session chooser: a click on the session shown keeps the ticks", picked && model.tickedSessions == ["fake-b"] && memory() == ["fake", "fake-b"], "saved=\(memory())")

        // A click on a ticked session swaps the two, here with an agent of the ticked one on screen.
        if let a = model.presentation().agentRows().first(where: { $0.agent.machine == second()?.id })?.agent { model.select(a.id) }
        await wait(1.0)
        let onTicked = model.selectedRef.map { $0.machine != model.primaryMachineID } == true
        model.chooseSession("fake-b")
        let swapped = await until { model.store.link == .live && model.snapshot.agents.count == 6 && second()?.shownSnapshot.agents.count == fakeAgents }
        report("session chooser: a click on a ticked session shows it and keeps the other ticked",
               onTicked && swapped && model.endpoint.session == "fake-b" && model.tickedSessions == ["fake"] && memory() == ["fake-b", "fake"]
                   && model.selectedRef.map { model.machine($0.machine) != nil } != false && model.machine(model.paneSlotMachine[.primary] ?? model.primaryMachineID) != nil,
               "onTicked=\(onTicked) shown=\(model.endpoint.session) ticked=\(model.tickedSessions) selected=\(model.selectedRef?.description ?? "-") saved=\(memory())")
        model.chooseSession("fake")
        _ = await bothUp(6)
        report("session chooser: and back again", model.endpoint.session == "fake" && model.tickedSessions == ["fake-b"] && memory() == ["fake", "fake-b"], "saved=\(memory())")

        // A relaunch: the launch rule reads the saved list.
        await launch(["fake", "fake-b"], all)
        let both = await bothUp(6)
        report("session chooser: a launch loads the saved pair", both && model.endpoint.session == "fake" && model.tickedSessions == ["fake-b"], "shown=\(model.endpoint.session) ticked=\(model.tickedSessions)")
        await launch(["renamed-away"], rows([("fake", true), ("idle", false)]))
        report("session chooser: a saved session that is gone, with nothing ticked, leaves nothing behind in the window",
               model.endpoint.session == "fake" && model.machines.count == 1 && memory() == ["renamed-away"], "machines=\(model.machines.map(\.id.rawValue)) saved=\(memory())")
        await launch(["fake", "idle"], all)
        model.refreshSessionList(); _ = await until { !model.sessionListLoading }
        await wait(1.0)
        report("session chooser: a ticked session that is stopped stays, down, and its box can be cleared",
               model.tickedSessions == ["idle"] && model.presentation().isDown(second()?.id ?? model.primaryMachineID), "ticked=\(model.tickedSessions) down=\(model.presentation().unreachable.map(\.rawValue))")
        await pictures("stopped")
        model.setSessionTicked("idle", false)
        report("session chooser: unticking it removes it", model.machines.count == 1 && memory() == ["fake"], "saved=\(memory())")
        await launch(["fake", "nowhere"], all)
        model.refreshSessionList(); _ = await until { !model.sessionListLoading }
        let listed = LoadedSessions.rows(listed: model.sessionRows, ticked: model.tickedSessions)
        report("session chooser: a ticked session Herdr no longer lists still has a row to untick", listed.map(\.name) == ["fake", "fake-b", "idle", "nowhere"] && listed.last?.running == false, "rows=\(listed.map(\.name))")
        model.setSessionTicked("nowhere", false)
        report("session chooser: and unticking it removes it", model.machines.count == 1 && memory() == ["fake"], "saved=\(memory())")

        model.sessionLister = originalLister
        if let m = originalMemory { defaults.set(m, forKey: key) } else { defaults.removeObject(forKey: key) }
        model.sessionChooserShown = false
        model.appearance = originalAppearance; model.mode = originalMode; model.agentViewEnabled = originalAgentView
        report("session chooser: the several-sessions steps leave Conn on session fake alone", model.endpoint.session == "fake" && model.machines.count == 1, "shown=\(model.endpoint.session) machines=\(model.machines.count)")
    }
}
