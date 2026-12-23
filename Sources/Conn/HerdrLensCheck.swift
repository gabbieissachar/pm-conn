// `--ui-check` steps for the Herdr client lens (ROADMAP N5, README "Herdr client mode"), against the stand-in Herdr only. Events are built and delivered inside this process to the app's
// own window and menu, never posted to the system, so no real key or mouse and no other app is touched.
//   attach:   showing the lens attaches the client by itself, locked; leaving the view detaches it after the grace and coming back attaches again; Stop keeps it stopped until Attach;
//             a scripted launch never attaches; a sidebar click while the lens is hidden brings it back and moves the client once it is up.
//   lock:     keys and mouse aimed at the locked client are dropped before the stand-in sees them; a Cmd chord passes; Cmd+L takes the keyboard and then a key reaches the client.
//   fit:      a window drag of five quick steps gives the client one size change, the grid is the area's fit, Fit Fleet to Window applies at once, and a narrow area keeps the grid.
//   follow:   a change of Herdr's focus pointer made by something else moves the sidebar highlight.
import SwiftUI
import ConnCore
import ConnTerminal

@MainActor
enum HerdrLensCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    /// One call to the stand-in's test controls (`fake.*`). Only ever the stand-in: a real session is refused by the caller.
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        model.fallback.view.needsDisplay = true; model.fallback.view.displayIfNeeded()
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private static func screen(_ model: AppModel) -> String {
        let v = model.fallback.view
        return v.visibleRowsText(0..<v.terminalDimensions.rows).joined(separator: "\n")
    }

    /// How many `size:` lines the stand-in client has printed: one at start and one for each window-size change it was told about.
    private static func sizeLines(_ model: AppModel) -> Int { screen(model).components(separatedBy: "size: ").count - 1 }
    private static func keyLines(_ model: AppModel) -> Int { screen(model).components(separatedBy: "key: ").count - 1 }

    private static func key(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown, in win: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
    }

    private static func mouse(_ type: NSEvent.EventType, at p: NSPoint, in win: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    static func run(model: AppModel, report: @escaping Report, wait: @escaping Wait) async {
        guard model.config.fixture, model.endpoint.isStandIn, let win = Capture.mainWindow() else {
            print("ui-check: SKIP the Herdr client lens (it needs the stand-in Herdr, --fixture, and a window)")
            return
        }
        func until(_ timeout: Double = 12, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        // The lens works on the Herdr client view with the Agent view off (the default): a click that shows the client view is the lens's, not the Agent view's.
        let saved = (agentView: model.agentViewEnabled, mode: model.mode, hide: model.hideHerdrSidebar, size: win.contentView?.frame.size ?? .zero)
        model.agentViewEnabled = false
        model.hideHerdrSidebar = false                  // the client reads Herdr's own config; no file is written
        if model.fallback.running { model.fallback.stop(); await until { !model.fallback.running } }
        model.lens.managed = true; model.lens.scripted = false; model.lens.stoppedByPerson = false; model.lens.endedByItself = false
        model.setWindowVisible(true)
        let occludedAtStart = !model.windowVisible
        defer {
            model.lens.managed = !Runtime.config.isScriptedLaunch; model.lens.scripted = Runtime.config.isScriptedLaunch
            model.lens.stoppedByPerson = false; model.lens.endedByItself = false; model.lens.pendingMove = nil
            model.fallback.stop()
            model.agentViewEnabled = saved.agentView; model.hideHerdrSidebar = saved.hide
        }

        // 1. Showing the lens attaches the client by itself, locked.
        model.mode = .editor; await wait(0.3)
        model.mode = .herdr
        await until(10) { model.fallback.running }
        await until(5) { screen(model).contains("FAKE HERDR SCREEN") }
        report("lens: showing the Herdr client view attaches the client by itself, with the keyboard locked",
               model.fallback.running && !model.fallback.lock.taken && !model.lens.keyboardTaken,
               "running=\(model.fallback.running) taken=\(model.fallback.lock.taken) occludedByMacOS=\(occludedAtStart)")
        await wait(1.0)
        await shot(model, "herdr-lens-locked.png")

        // 2. The client is sized to the pane: the stand-in's own size line is the host's grid, and the host says the same.
        await wait(0.6)
        let g = model.fallback.grid
        let fit = model.lens.fit
        let sized = screen(model).contains("size: \(g.cols)x\(g.rows)")
        report("lens: the client is as big as the pane area holds (the stand-in's terminal reports the host's grid)", sized && fit == .grid(g) && g.cols >= ClientFleetFit.minimumColumns,
               "grid=\(g.cols)x\(g.rows) fit=\(String(describing: fit)) standInSaw=\(sized)")

        // 3. Locked: a key, Return, a click and a drag aimed at the client are dropped; a Command chord passes.
        let view = model.fallback.view
        if view.window === win, let w = win.contentView {
            win.makeFirstResponder(view)                          // the view holds the keyboard, as after a Tab into it
            let inView = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let events = [key("x", 7, in: win), key("\r", 36, in: win), key("x", 7, type: .keyUp, in: win), mouse(.leftMouseDown, at: inView, in: win),
                          mouse(.leftMouseUp, at: inView, in: win), mouse(.leftMouseDragged, at: inView, in: win)].compactMap { $0 }
            let keysBefore = keyLines(model)
            var passed = 0
            // The first key that meets a locked view holding the keyboard takes it away, so the view is given the keyboard again before each event (a Tab into it before each one).
            for e in events { win.makeFirstResponder(view); if let p = model.fallback.filter(e) { passed += 1; win.sendEvent(p) } }
            await wait(1.0)
            report("lens: locked, keys and mouse aimed at the client are dropped before the client sees them", events.count == 6 && passed == 0 && keyLines(model) == keysBefore,
                   "events=\(events.count) passed=\(passed) keyLinesBefore=\(keysBefore) after=\(keyLines(model))")
            let chord = key("c", 8, [.command], in: win)
            report("lens: locked, a Command chord passes (the menu takes it)", chord.map { model.fallback.filter($0) === $0 } ?? false, "")
            _ = w
        } else {
            print("ui-check: SKIP the lock's event steps (the client's view is not in the main window: mode=\(model.mode.rawValue))")
        }

        // 4. Cmd+L takes the keyboard (the menu item), and then a key reaches the client; Cmd+L again locks it.
        func cmdL() -> String {
            var found: [String] = []
            func walk(_ m: NSMenu) { for i in m.items { if i.keyEquivalent == "l", i.keyEquivalentModifierMask.contains(.command) { found.append("\(i.title)[enabled=\(i.isEnabled)]") }; if let sub = i.submenu { walk(sub) } } }
            if let m = NSApp.mainMenu { walk(m) }
            return found.joined(separator: ", ")
        }
        let menuItems = cmdL()
        let toggles0 = model.lens.toggles
        let h1 = await AgentViewCheck.press("l", 37, [.command], wait: wait)
        await until(3) { model.lens.keyboardTaken }
        let taken = model.fallback.lock.taken && model.lens.keyboardTaken
        var reached = false
        if view.window === win, let x = key("x", 7, in: win), let ret = key("\r", 36, in: win) {
            let before = keyLines(model)
            for e in [x, ret] { if let p = model.fallback.filter(e) { win.sendEvent(p) } }
            await until(5) { keyLines(model) > before }
            reached = keyLines(model) > before
        }
        report("lens: Cmd+L takes the keyboard, and a key then reaches the client", h1 && taken && reached, "handled=\(h1) taken=\(taken) reached=\(reached) running=\(model.fallback.running) driving=\(model.herdrClientDriving) toggles=\(model.lens.toggles - toggles0) cmdLItems=[\(menuItems)]")
        await shot(model, "herdr-lens-taken.png")
        let h2 = await AgentViewCheck.press("l", 37, [.command], wait: wait)
        await until(3) { !model.lens.keyboardTaken }
        report("lens: Cmd+L again gives the keyboard back: locked", h2 && !model.fallback.lock.taken && !model.lens.keyboardTaken, "handled=\(h2) taken=\(model.fallback.lock.taken)")

        // 5. A window drag of five quick steps is one size change for the client; the final grid is the area's fit.
        let size0 = win.contentView?.frame.size ?? .zero
        let lines0 = sizeLines(model), commits0 = model.fallback.host.commits
        for i in 1...5 { win.setContentSize(NSSize(width: size0.width - CGFloat(i) * 16, height: size0.height)); await wait(0.04) }
        await wait(1.2)
        let lines1 = sizeLines(model)
        let g1 = model.fallback.grid
        report("lens: a window drag of five quick steps gives the client one size change", lines1 - lines0 == 1 && model.fallback.host.commits - commits0 == 1,
               "size lines +\(lines1 - lines0) commits +\(model.fallback.host.commits - commits0) grid \(g.cols)x\(g.rows) -> \(g1.cols)x\(g1.rows)")
        await wait(0.3)
        report("lens: after the drag the client's grid is the area's fit", model.lens.fit == .grid(g1), "fit=\(String(describing: model.lens.fit)) grid=\(g1.cols)x\(g1.rows)")

        // 6. Fit Fleet to Window applies the area now: with a debounce of half a minute the drag's grid is held until it is asked for.
        model.fallback.host.debounce.delay = 30; model.fallback.host.debounce.maxWait = 60
        win.setContentSize(NSSize(width: size0.width - 160, height: size0.height)); await wait(0.5)
        let held = model.fallback.grid
        model.fitHerdrFleetToWindow(); await wait(0.5)
        let fitted = model.fallback.grid
        report("lens: Fit Fleet to Window applies the area at once", held == g1 && fitted != held && model.lens.fit == .grid(fitted), "held=\(held.cols)x\(held.rows) fitted=\(fitted.cols)x\(fitted.rows)")
        model.fallback.host.debounce.delay = 0.25; model.fallback.host.debounce.maxWait = 2

        // 7. A window too narrow for Herdr's screen: the client keeps its grid and the fit says why.
        let before = model.fallback.grid
        win.setContentSize(NSSize(width: 300, height: size0.height)); await wait(1.5)
        let narrowFit = model.lens.fit
        if case .tooNarrow? = narrowFit {
            report("lens: under 65 columns the client keeps its grid and the pane says why", model.fallback.grid == before && ClientFleetFit.notice(for: narrowFit!) != nil,
                   "grid=\(model.fallback.grid.cols)x\(model.fallback.grid.rows) fit=\(String(describing: narrowFit))")
            await shot(model, "herdr-lens-too-narrow.png")
        } else {
            print("ui-check: SKIP the too-narrow step (the window cannot be made narrow enough: pane area fit=\(String(describing: narrowFit)), content width \(win.contentView?.frame.width ?? 0)); the pty test and lab run B cover it")
        }
        win.setContentSize(saved.size); await wait(1.0)

        // 8. A change of the focus pointer made by something else moves the sidebar highlight (no loop).
        let list = model.snapshot.prioritized
        if let target = list.first(where: { $0.tabID != model.snapshot.focusedTabID }), fake(model, "fake.set_focus", ["pane_id": target.pane]) {
            await until(8) { model.selectedRef == target.id }
            report("lens: a focus change made by something else moves the sidebar highlight", model.selectedRef == target.id, "selected=\(model.selectedRef.map { $0.pane } ?? "-") want=\(target.pane)")
        } else {
            print("ui-check: SKIP the focus-follow step (no second tab, or the stand-in refused fake.set_focus)")
        }

        // 9. Leaving the view: the client stays for the grace, then is detached; coming back attaches it again.
        model.mode = .editor; await wait(1.0)
        let stillThere = model.fallback.running
        let t0 = Date()
        await until(12) { !model.fallback.running }
        let detachedAfter = Date().timeIntervalSince(t0) + 1.0
        report("lens: leaving the view keeps the client for the grace, then detaches it", stillThere && !model.fallback.running && detachedAfter >= ClientLensAttach.hideGrace - 1.5,
               "stillRunningAt1s=\(stillThere) detachedAfter=\(String(format: "%.1f", detachedAfter))s grace=\(ClientLensAttach.hideGrace)s")
        model.mode = .herdr
        await until(10) { model.fallback.running }
        await wait(1.5)
        // The view was sized to the area before the client started, so the stand-in saw one size (its own start line), not the placeholder's and then the fit.
        let gNow = model.fallback.grid
        report("lens: coming back to the view attaches the client again, locked, already at the fleet's size", model.fallback.running && !model.fallback.lock.taken && sizeLines(model) == 1 && screen(model).contains("size: \(gNow.cols)x\(gNow.rows)"),
               "running=\(model.fallback.running) sizeLines=\(sizeLines(model)) grid=\(gNow.cols)x\(gNow.rows)")
        let bgOK = model.fallback.host.layer?.backgroundColor == model.fallback.view.nativeBackgroundColor.cgColor
        report("lens: the area around the client's screen is the terminal's own background", bgOK, "")
        // A quick switch away and back inside the grace keeps the same client.
        let pid = model.fallback.view.process.shellPid
        model.mode = .editor; await wait(1.0); model.mode = .herdr; await wait(1.0)
        report("lens: a quick switch away and back inside the grace keeps the same client", model.fallback.running && model.fallback.view.process.shellPid == pid, "running=\(model.fallback.running)")

        // 10. Stop keeps it stopped until Attach.
        model.stopHerdrClient()
        await until(8) { !model.fallback.running }
        model.mode = .editor; await wait(0.3); model.mode = .herdr; await wait(1.5)
        let staysStopped = !model.fallback.running
        model.attachHerdrClient()
        await until(8) { model.fallback.running }
        report("lens: after Stop the lens does not attach again by itself; Attach does", staysStopped && model.fallback.running, "stayedStopped=\(staysStopped) attached=\(model.fallback.running)")

        // 11. A scripted launch never attaches.
        model.stopHerdrClient()
        await until(8) { !model.fallback.running }
        model.lens.stoppedByPerson = false; model.lens.scripted = true
        model.mode = .editor; await wait(0.3); model.mode = .herdr; await wait(1.5)
        report("lens: a scripted launch never attaches the client", !model.fallback.running, "running=\(model.fallback.running)")
        model.lens.scripted = false

        // 12. A sidebar click while the lens is hidden shows it and moves the client once it is up.
        model.mode = .editor
        model.lens.stoppedByPerson = false
        await until(12) { !model.fallback.running }
        if let target = model.snapshot.prioritized.first(where: { $0.tabID != model.snapshot.focusedTabID }) {
            model.sidebarOpenAgent(target)
            // The stand-in never moves Herdr's focus pointer, so the move is typed, not confirmed (the sidebar then goes back and says so): the move ran when the model reports it navigating.
            var sawNavigating = false
            await until(15) { sawNavigating = sawNavigating || model.herdrNavigating; return model.fallback.running && model.lens.pendingMove == nil && sawNavigating }
            report("lens: a sidebar click while the lens is hidden shows it, attaches, and moves the client once it is up",
                   model.mode == .herdr && model.fallback.running && model.lens.pendingMove == nil && sawNavigating,
                   "mode=\(model.mode.rawValue) running=\(model.fallback.running) pending=\(model.lens.pendingMove != nil) typedTheMove=\(sawNavigating)")
        } else {
            print("ui-check: SKIP the hidden-click step (no agent in another tab)")
        }
        model.mode = saved.mode == .herdr ? .editor : saved.mode
    }
}
