// `--ui-check` steps for the Agent-view flag (README "The Agent view flag"). They press keys the way the other checks do: events
// built and delivered to the app's own menu inside this process, never posted to the system.
//   runOff: the Agent view is off. It is unreachable (no Opt+Cmd+2, no menu entry, no code path), its commands are gone, and every
//           session jump (Cmd+K, Cmd+1..9, Cmd+J, Cmd+[ and Cmd+], the sidebar) shows the session in the Herdr client view.
//   runOn:  the Agent view is on. Cmd+K shows the session in the Herdr client view; the other jumps go to the Agent view as before.
//   runMenus: `CONN_UI_CHECK_ONLY=agent-menus`, the steps whose result depends on the menus of a launch with the Agent view on
//             (`--agent-view`). The full run calls the same functions, so a new step of that kind goes into one of them.
import SwiftUI
import ConnCore

@MainActor
enum AgentViewCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    /// A key press delivered to the main menu; true when a menu item took it. The menu runs its action on a later turn.
    static func press(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, wait: Wait) async -> Bool {
        guard let win = Capture.mainWindow(),
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
        else { return false }
        let handled = NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
        await wait(0.4)
        return handled
    }

    private static func titles(_ menu: String) -> [String] {
        NSApp.mainMenu?.items.first { $0.title == menu }?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// Where a jump should leave things: the Herdr client view, the session selected, no client attached, no pane streaming.
    private static func shown(_ model: AppModel, _ id: AgentRef?, mode: CenterMode = .herdr) -> Bool {
        model.mode == mode && model.selectedRef == id && !model.fallback.running && (mode == .agent || model.primary.paneID == nil)
    }

    /// `menusMatchFlag`: the menus were built with the Agent view off (the launch had the flag off), so their items can be checked.
    /// SwiftUI builds them once, at launch; in a launch with the flag on they still show the Agent view's items here, and the
    /// commands behind them must then do nothing on their own (the model refuses the Agent view).
    static func runOff(model: AppModel, menusMatchFlag: Bool, report: Report, wait: Wait) async {
        model.agentViewEnabled = false
        model.mode = .herdr
        model.showSwitcher = false
        await wait(0.8)
        let list = model.agentOrder
        report("Agent view off: only the Herdr client and the Editor are views", model.viewPolicy.modes == [.herdr, .editor], "modes=\(model.viewPolicy.modes.map(\.rawValue))")
        model.mode = .agent; await wait(0.2)
        report("Agent view off: asking for the Agent view in code lands on the Herdr client", model.mode == .herdr && model.primary.paneID == nil, "mode=\(model.mode.rawValue)")
        model.mode = .editor; model.mode = .agent; await wait(0.2)
        report("Agent view off: asking for it from the Editor lands on the Herdr client", model.mode == .herdr, "mode=\(model.mode.rawValue)")

        // Menus: no Agent entry, no Opt+Cmd+2, no history, compare or pane-zoom command.
        let layout = NSApp.mainMenu?.items.first { $0.title == "Layout" }?.submenu?.items.filter { !$0.isSeparatorItem }.prefix(2).map { "\($0.title) [\($0.keyEquivalent)]" } ?? []
        let layoutAll = titles("Layout"), agentsAll = titles("Agents")
        func menuReport(_ name: String, _ ok: Bool, _ detail: String) {
            if menusMatchFlag { report(name, ok, detail) } else { print("ui-check: SKIP \(name) (this launch built its menus with the Agent view on; run without --agent-view)") }
        }
        menuReport("Agent view off: the Layout menu offers Herdr client (Opt+Cmd+1) and Editor (Opt+Cmd+3) and no Agent entry",
                   layout == ["Herdr client [1]", "Editor [3]"] && !layoutAll.contains("Agent"), "layout=\(layout)")
        let gone = ["Make Pane Text Bigger", "Make Pane Text Smaller", "Pane Text Fits the Pane"].allSatisfy { !layoutAll.contains($0) }
            && ["Scroll Back (Show History)", "Back to Live Pane", "Compare with Previous Agent", "Close Comparison"].allSatisfy { !agentsAll.contains($0) }
        menuReport("Agent view off: the history, compare and pane-zoom commands are not in the menus", gone, "Layout=\(layoutAll) Agents=\(agentsAll)")
        await commandsDoNothingOff(model: model, menusMatchFlag: menusMatchFlag, report: report, wait: wait)

        guard list.count > 4 else { print("ui-check: not enough agents for the session-jump checks"); return }
        // Every jump starts from the Editor, so each also proves it leaves another view for the Herdr client view.
        model.mode = .editor; await wait(0.2)
        let hk = await press("k", 40, [.command], wait: wait)
        let opened = model.showSwitcher
        model.showSwitcher = false
        report("Agent view off: Cmd+K opens the quick switcher", hk && opened, "handled=\(hk)")
        model.select(list[3].id, via: .quickSwitcher); await wait(0.4)
        report("Agent view off: picking a session in the quick switcher shows it in the Herdr client view", shown(model, list[3].id), "mode=\(model.mode.rawValue) selected=\(model.selectedAgent?.name ?? "nil") clientRunning=\(model.fallback.running)")
        model.mode = .editor; await wait(0.2)
        let h3 = await press("3", 20, [.command], wait: wait)
        report("Agent view off: Cmd+3 shows the third agent in the Herdr client view", h3 && shown(model, list[2].id), "handled=\(h3) mode=\(model.mode.rawValue) selected=\(model.selectedAgent?.name ?? "nil")")
        model.mode = .editor; await wait(0.2)
        let nextWaiting = model.snapshot.nextWaiting(after: model.selectedRef)?.id
        let hj = await press("j", 38, [.command], wait: wait)
        report("Agent view off: Cmd+J shows the next agent waiting on you in the Herdr client view", hj && nextWaiting != nil && shown(model, nextWaiting), "handled=\(hj) mode=\(model.mode.rawValue) selected=\(model.selectedAgent?.name ?? "nil")")
        model.mode = .editor; await wait(0.2)
        let nextID = model.snapshot.agent(after: model.selectedRef, offset: 1, asks: model.openAsks.visible())?.id
        let hn = await press("]", 30, [.command], wait: wait)
        report("Agent view off: Cmd+] shows the next agent in the Herdr client view", hn && shown(model, nextID), "handled=\(hn) mode=\(model.mode.rawValue) selected=\(model.selectedAgent?.name ?? "nil")")
        model.mode = .editor; await wait(0.2)
        model.sidebarOpenAgent(list[1]); await wait(0.4)
        report("Agent view off: a sidebar click with no client attached shows the agent in the Herdr client view", shown(model, list[1].id), "mode=\(model.mode.rawValue) selected=\(model.selectedAgent?.name ?? "nil")")
        model.mode = .editor; await wait(0.2)
        model.sidebarOpenWorkspace(list[2].workspaceID); await wait(0.4)
        report("Agent view off: a sidebar click on a space shows the Herdr client view", model.mode == .herdr && model.primary.paneID == nil, "mode=\(model.mode.rawValue)")

        // What a person sees with the flag off: the two-segment switcher and the Attach pane; then a failed attach in that same view.
        model.selectWorkspace(list[0].workspaceID); model.select(list[0].id, via: .quickSwitcher); await wait(1)
        await shot(model, "agent-view-off-herdr-client.png")
        if model.endpoint.isStandIn {
            model.attachHerdrClient(); await wait(3)
            let failed = !model.fallback.running
            report("Agent view off: attaching the Herdr client keeps the Herdr client view, and a failed attach shows why there, never the Agent view",
                   model.mode == .herdr && (!failed || (model.fallback.failureText != nil || model.herdrClientError != nil || model.fallback.exitCode != nil)),
                   "mode=\(model.mode.rawValue) running=\(model.fallback.running) failure=\(model.fallback.failureText != nil) exit=\(model.fallback.exitCode.map(String.init) ?? "-")")
            await shot(model, "agent-view-off-attach-result.png")
            if model.fallback.running { model.fallback.stop(); await wait(0.5) }
        } else {
            print("ui-check: SKIP failed attach (it would start a client on a real Herdr session)")
        }
    }

    /// The Agent view off: its three commands do nothing. `menusMatchFlag` false (a launch with the flag on): the menus still hold the
    /// items and take the keys, and the model has to refuse; true: there is no item to take them.
    static func commandsDoNothingOff(model: AppModel, menusMatchFlag: Bool, report: Report, wait: Wait) async {
        let modeBefore = model.mode
        let h2 = await press("2", 19, [.command, .option], wait: wait)
        report("Agent view off: Opt+Cmd+2 does nothing", (!menusMatchFlag || !h2) && model.mode == modeBefore, "handled=\(h2) mode=\(model.mode.rawValue)")
        let hy = await press("y", 16, [.command], wait: wait)
        report("Agent view off: Cmd+Y does nothing (no history, no empty view)", (!menusMatchFlag || !hy) && model.primaryHistory == nil && model.mode == .herdr, "handled=\(hy) mode=\(model.mode.rawValue)")
        let hb = await press("\\", 42, [.command], wait: wait)
        model.toggleCompare(); await wait(0.2)
        report("Agent view off: compare cannot be opened", (!menusMatchFlag || !hb) && model.compareRef == nil, "handled=\(hb) compare=\(model.compareRef?.description ?? "nil")")
    }

    /// Pane zoom and history on their keys, then the Ctrl and Alt chords against every menu the launch built. `menuReport` skips a step
    /// that needs the Agent view's items in a launch without them.
    static func paneMenus(model: AppModel, win: NSWindow, report: Report, menuReport: Report, wait: Wait) async {
        func keyEvent(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
        }
        func press(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
            guard let e = keyEvent(chars, code, flags) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
        }
        model.setPaneZoom(1); await wait(0.3)
        let up = press("=", 24, [.command]); await wait(0.3)
        menuReport("Cmd+= makes the pane text bigger", up && model.paneZoom == 1.1, "zoom=\(model.paneZoom)")
        let d1 = press("-", 27, [.command]); await wait(0.3); let z1 = model.paneZoom
        let d2 = press("-", 27, [.command]); await wait(0.3)
        menuReport("Cmd+- makes it smaller", d1 && z1 == 1.0 && d2 && model.paneZoom == 0.9, "zoom \(z1) then \(model.paneZoom)")
        let reset = press("0", 29, [.command]); await wait(0.3)
        menuReport("Cmd+0 returns to the fit", reset && model.paneZoom == 1.0, "zoom=\(model.paneZoom)")
        model.closeHistory(); await wait(0.2)
        // The menu runs its action on a later turn of the run loop, so each press is followed by a short wait.
        let handled1 = press("y", 16, [.command]); await wait(0.3); let opened = model.primaryHistory != nil
        let handled2 = press("y", 16, [.command]); await wait(0.3); let closed = model.primaryHistory == nil
        menuReport("Cmd+Y swaps in the history and Cmd+Y swaps it out", handled1 && opened && handled2 && closed, "handled=\(handled1)/\(handled2) opened=\(opened) closed=\(closed) mode=\(model.mode.rawValue) privacy=\(model.privacy) agent=\(model.selectedAgent?.name ?? "nil")")
        // Ownership rule: no menu shortcut claims a Ctrl or Alt chord without Command, so those keys stay the pane's.
        func stateKey() -> String {
            "\(model.paneZoom)|\(model.primaryHistory != nil)|\(model.selectedRef.map(String.init(describing:)) ?? "-")|\(model.mode.rawValue)|\(model.privacy)|\(model.showSwitcher)|\(model.showWeb)|\(model.sidebarVisible)|\(model.compareRef?.description ?? "-")"
        }
        let before = stateKey()
        var claimed: [String] = []
        for (chars, code) in [("=", UInt16(24)), ("-", 27), ("0", 29), ("y", 16), ("j", 38), ("k", 40), ("1", 18), ("2", 19), ("[", 33), ("]", 30), ("\\", 42), ("l", 37), ("r", 15), ("s", 1), ("f", 3), ("b", 11), ("n", 45), ("o", 31), ("w", 13), ("g", 5)] {
            for (name, flags) in [("Ctrl", NSEvent.ModifierFlags.control), ("Alt", .option), ("Ctrl+Alt", [.control, .option]), ("Ctrl+Shift", [.control, .shift]), ("Alt+Shift", [.option, .shift])] where press(chars, code, flags) { claimed.append("\(name)+\(chars)") }
        }
        await wait(0.3)
        let after = stateKey()
        report("no menu shortcut claims a Ctrl or Alt chord (they stay the pane's), and nothing changed", claimed.isEmpty && before == after, "claimed=\(claimed) unchanged=\(before == after)")
    }

    /// The Layout menu's three views, and Opt+Cmd+1/2/3.
    static func viewMenus(model: AppModel, menuReport: Report, wait: Wait) async {
        let order = CenterMode.allCases.map(\.rawValue)
        let chordMask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        if let layout = NSApp.mainMenu?.items.first(where: { $0.title == "Layout" })?.submenu {
            let first = Array(layout.items.prefix(3))
            menuReport("the Layout menu lists the views in that order with Opt+Cmd+1/2/3",
                   first.map(\.title) == order && first.map(\.keyEquivalent) == ["1", "2", "3"] && first.allSatisfy { $0.keyEquivalentModifierMask.intersection(chordMask) == [.command, .option] },
                   "items=\(first.map { "\($0.title) [\($0.keyEquivalent)]" })")
        } else {
            menuReport("the Layout menu lists the views in that order with Opt+Cmd+1/2/3", false, "no Layout menu")
        }
        if let win = Capture.mainWindow() {
            func optCmd(_ digit: String, _ code: UInt16) async -> Bool {
                guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: win.windowNumber, context: nil, characters: digit, charactersIgnoringModifiers: digit, isARepeat: false, keyCode: code) else { return false }
                let handled = NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
                await wait(0.4)     // the menu runs its action on a later turn of the run loop
                return handled
            }
            let h1 = await optCmd("1", 18); let m1 = model.mode, running1 = model.fallback.running
            let h2 = await optCmd("2", 19); let m2 = model.mode
            let h3 = await optCmd("3", 20); let m3 = model.mode
            menuReport("Opt+Cmd+1 is the Herdr client, Opt+Cmd+2 the Agent view and Opt+Cmd+3 the Editor; the shortcut does not attach the client",
                   h1 && m1 == .herdr && !running1 && h2 && m2 == .agent && h3 && m3 == .editor, "handled=\(h1)/\(h2)/\(h3) modes=\(m1.rawValue)/\(m2.rawValue)/\(m3.rawValue) clientRunning=\(running1)")
            _ = await optCmd("2", 19)
            await until(wait) { model.mode == .agent && model.primary.state == .live }
            menuReport("Opt+Cmd+2 brings the Agent view and its stream back", model.mode == .agent && model.primary.state == .live, "mode=\(model.mode.rawValue) state=\(model.primary.state)")
        }
    }

    /// Run after the one plain full check, in place of a second full run (`.claude/references/testing.md`). It fails, rather than
    /// skips, in a launch whose menus were built with the Agent view off: a skip would look like a pass.
    static func runMenus(model: AppModel, menusHaveAgentView: Bool, report: Report, wait: Wait) async {
        guard menusHaveAgentView else {
            report("agent-menus needs the menus of a launch with the Agent view on", false, "this launch built them with it off: run it with --agent-view")
            return
        }
        guard let win = Capture.mainWindow() else { report("agent-menus needs the main window", false, ""); return }
        model.agentViewEnabled = false; model.mode = .herdr; model.showSwitcher = false
        await wait(0.8)
        await commandsDoNothingOff(model: model, menusMatchFlag: false, report: report, wait: wait)
        model.agentViewEnabled = true; model.mode = .agent; await wait(1)
        // A live pane to zoom and to open the history of, as the full run has by this point.
        let list = model.snapshot.prioritized
        model.select(list[list.count / 2].id); await wait(0.5)
        await until(wait) { model.primary.state == .live && model.primary.stats.frames > 0 }
        let zoom = model.paneZoom
        await paneMenus(model: model, win: win, report: report, menuReport: report, wait: wait)
        model.setPaneZoom(zoom)
        await viewMenus(model: model, menuReport: report, wait: wait)
        // The steps that read the whole menu bar: a plain launch never builds Cmd+Y and Cmd+\, even once the view is switched on.
        SidebarCheck.keyClash(report: report)
        NewMarkdownCheck.keyClash(report: report)
        EditorTabsCheck.keyClash(report: report)
        UICheck.shortcutAudit(report: report)
    }

    private static func until(_ wait: Wait, _ done: () -> Bool) async {
        var t = 0.0
        while !done() && t < 12 { await wait(0.1); t += 0.1 }
    }

    static func runOn(model: AppModel, report: Report, wait: Wait) async {
        let list = model.agentOrder
        guard model.agentViewEnabled, list.count > 4 else { return }
        model.mode = .agent; await wait(0.3)
        model.select(list[1].id, via: .quickSwitcher); await wait(0.5)
        report("Agent view on: picking a session in the quick switcher shows it in the Herdr client view", shown(model, list[1].id), "mode=\(model.mode.rawValue) selected=\(model.selectedAgent?.name ?? "nil") clientRunning=\(model.fallback.running)")
        model.mode = .editor; await wait(0.2)
        model.select(list[2].id, via: .quickSwitcher); await wait(0.4)
        report("Agent view on: the same from the Editor", shown(model, list[2].id), "mode=\(model.mode.rawValue)")
        let h3 = await press("3", 20, [.command], wait: wait)
        report("Agent view on: Cmd+3 still shows the agent in the Agent view", h3 && shown(model, list[2].id, mode: .agent), "handled=\(h3) mode=\(model.mode.rawValue)")
        model.mode = .herdr; await wait(0.2)
        let hj = await press("j", 38, [.command], wait: wait)
        report("Agent view on: Cmd+J still goes to the Agent view", hj && model.mode == .agent, "handled=\(hj) mode=\(model.mode.rawValue)")
        model.mode = .editor; await wait(0.2)
        model.select(list[0].id, via: .quickSwitcher); await wait(0.4)
        await shot(model, "agent-view-on-herdr-client.png")
        model.mode = .agent; await wait(1)
    }
}
