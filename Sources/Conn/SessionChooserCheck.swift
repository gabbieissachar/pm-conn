// `--ui-check` steps for the Herdr session chooser (README "Choosing the Herdr session"), against the stand-ins: `run.sh --fixture` serves the session `fake` (24 agents), the session
// `fake-b` (6 agents) and a folder with no server (`idle`, a stopped session), and the stand-in `herdr` lists them as Herdr lists its own.
//
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=session-chooser ./run.sh --fixture --ui-check     (`CONN_UI_CHECK_SHOT_DIR=DIR` also writes the pictures, light and dark)
//
// What it proves: the list the app reads and shows (running first, the stopped one last, no unnamed default, only the running ones can be picked); a pick switches the endpoint, the
// store, the pane stream, the client and everything tied to one session's pane ids, remembers `[name]`, and leaves sending off; a pick that cannot be honoured changes nothing; the
// launch rule's outcomes (the session chosen last time, the only running one, asking and why) and what the status bar and the Herdr client view then say; a launch's client attach that
// waits for a session; and a running client that follows a switch. The launch is explicit (`--session fake`), so it leaves the remembered choice alone, and this check restores it.
// SwiftUI builds no accessibility tree for an inert background window, so the steps read the model; the pictures are what a person looks at.
import SwiftUI
import ConnCore

@MainActor
enum SessionChooserCheck {
    /// The chooser's own view as pixels, in the appearance the model is in, on the window's background as a popover has one. A popover's content view alone is drawn without the
    /// material behind it, so a picture of that would not show what a person sees in the dark appearance.
    static func picture(of model: AppModel, to url: URL, wait: (Double) async -> Void) async {
        let dark = model.themeIsDark
        let host = NSHostingView(rootView: AnyView(SessionChooserView().environmentObject(model).background(Color(nsColor: .windowBackgroundColor)).ignoresSafeArea()))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        // In a window of its own that is never put on a screen: laid over the main window's content it would take the window's own lines (the status bar's edge) into the picture.
        let own = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        own.isReleasedWhenClosed = false
        own.appearance = host.appearance
        own.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        await wait(0.4)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        Capture.writePNG(rep, to: url)
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn, model.sessionPhase == .connected, model.endpoint.session == "fake" else {
            print("ui-check: SKIP session chooser (needs the stand-in Herdr on its session fake)"); return
        }
        let defaults = AppModel.defaults
        // `fake` is the stand-in the other checks of a full run add agents to (and cannot take them away), so its count is read here and not assumed; `fake-b` is no check's session.
        let fakeAgents = model.snapshot.agents.count
        let key = model.sessionMemoryKey          // a fixture launch keeps its own list: `conn.herdr.sessions.standin`, not the real one
        let realListBefore = defaults.array(forKey: SessionMemory.defaultsKey) as? [String]
        let originalMemory = defaults.object(forKey: key)
        let originalLister = model.sessionLister
        let originalMode = model.mode, originalAppearance = model.appearance
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        func until(_ timeout: Double = 15, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func memory() -> [String] { SessionMemory.load(from: defaults, key: key) }
        func restore() async {
            model.sessionLister = originalLister
            model.fallback.stop()
            _ = await until(5) { !model.fallback.running }
            if model.sessionPhase != .connected || model.endpoint.session != "fake" { model.chooseSession("fake"); _ = await until { model.store.link == .live && model.snapshot.agents.count > 3 } }
            if let m = originalMemory { defaults.set(m, forKey: key) } else { defaults.removeObject(forKey: key) }
            model.sessionChooserShown = false
            model.appearance = originalAppearance; model.mode = originalMode
        }
        /// The status bar's session text opens the chooser as a popover: is there one on screen now (a window of its own, which a window capture does not see)?
        func popoverOpen() -> Bool { NSApp.windows.contains { $0.className.contains("Popover") && $0.contentView != nil } }
        func chooserShot(_ name: String) async {
            if let dir = shots { await picture(of: model, to: dir.appendingPathComponent(name), wait: wait) }
        }
        /// Open the popover from the status bar (the same flag the menu item sets), say whether it opened, take the picture of its content, close it.
        func popoverShot(_ name: String) async -> Bool {
            model.sessionChooserShown = true
            await wait(1.2)
            let opened = popoverOpen()
            await chooserShot(name)
            model.sessionChooserShown = false
            await wait(0.4)
            return opened
        }
        func windowShot(_ name: String) async {
            model.toastText = nil; model.toastDetail = nil             // a notice from an earlier step is not part of the picture
            if let dir = shots { await Capture.window(to: dir.appendingPathComponent(name), webSnapshots: false) }
        }
        func rows(_ names: [(String, Bool)]) -> SessionListing { .sessions(HerdrSessions.ordered(names.map { HerdrSessionInfo(name: $0.0, running: $0.1) })) }
        defer { if let m = originalMemory { defaults.set(m, forKey: key) } else { defaults.removeObject(forKey: key) } }

        model.agentViewEnabled = true; model.mode = .agent; model.watchOn = false; model.ext.leaveCentre()
        // A window of a known size: an inert background window may open at the minimum size, and the pictures are of the layout a person has.
        let win = Capture.mainWindow()
        let originalSize = win?.contentView?.frame.size
        win?.setContentSize(NSSize(width: 1500, height: 900))
        defer { if let s = originalSize { win?.setContentSize(s) } }
        await wait(0.8)
        report("session chooser: an explicit launch (--session fake) leaves the remembered choice alone", defaults.object(forKey: key) == nil, "saved=\(String(describing: defaults.object(forKey: key)))")

        // 1. The list the app reads from the stand-in `herdr session list --json`.
        model.refreshSessionList()
        _ = await until { model.sessionListing != nil && !model.sessionListLoading }
        // A launch with stand-in machines leaves its `fake-m2`, ... folders in this copy's fixture folder, where they list as stopped sessions: not this check's.
        let listed = model.sessionRows.filter { !$0.name.hasPrefix("fake-m") }
        report("session chooser: the list is Herdr's own: the running sessions first (fake, fake-b), the stopped one (idle) last, and no unnamed default",
               listed.map(\.name) == ["fake", "fake-b", "idle"] && listed.map(\.running) == [true, true, false], "rows=\(listed.map { "\($0.name):\($0.stateLabel)" }) failure=\(model.sessionListFailure ?? "-")")
        report("session chooser: only a running session can be picked", listed.map(\.selectable) == [true, true, false], "selectable=\(listed.map(\.selectable))")

        // 2. Things that belong to the old session: a selected agent, a message held for it, a control receipt, sending on.
        SendingMemory.forget(model.primaryMachineID, in: AppModel.defaults, key: model.sendingMemoryKey)      // an earlier run may have left a choice
        let agents = model.snapshot.prioritized
        model.select(agents[2].id); await wait(0.3)
        model.compose = "session check: held"
        model.send()
        let heldBefore = model.held?.phase == .held
        var ledger = model.controls
        _ = ledger.refuse(.interrupt, agent: agents[2], session: "fake", reason: "session check", now: Date())
        model.controls = ledger
        let receiptBefore = model.controlReceipt(for: agents[2].id) != nil
        let writesBefore = model.writesEnabled
        report("session chooser: before the switch there is a selection, a held message, a receipt and sending is on (the fixture's --write fake)",
               model.selectedRef == agents[2].id && heldBefore && receiptBefore && writesBefore, "selected=\(model.selectedRef?.description ?? "-") held=\(heldBefore) receipt=\(receiptBefore) writes=\(writesBefore)")

        // The reader's asks: one for a pane of each session. Polling is held still while the check feeds the store by hand.
        let askTime = "2026-12-14T09:00:00.000000+00:00"
        let askFeed = OpenAsksFeed.parse(Data("""
        {"status":"ok","generated_at":"\(askTime)","as_of":"\(askTime)","asks":[
          {"pane_id":"w01:p1","herdr":"fake","session":"00000000-0000-4000-8000-0000000000a1","message":"turn-a1","lines":["an ask for fake"],"at":"\(askTime)","tags":[],"older":false},
          {"pane_id":"w01:p2","herdr":"fake-b","session":"00000000-0000-4000-8000-0000000000b2","message":"turn-b2","lines":["an ask for fake-b"],"at":"\(askTime)","tags":[],"older":false}]}
        """.utf8))
        model.openAsks.pollingPaused = true
        defer { model.openAsks.pollingPaused = false }
        model.openAsks.apply(askFeed)
        let asksBefore = model.openAsks.listed().values.compactMap(\.herdr).sorted()

        // 3. A pick: switch to fake-b.
        let storeBefore = model.store
        let picked = model.chooseSession("fake-b")
        _ = await until { model.store.link == .live && model.snapshot.agents.count == 6 }
        report("session chooser: picking fake-b connects the endpoint and a new store to it (live, its 6 agents), without quitting",
               picked && model.endpoint.session == "fake-b" && model.sessionPhase == .connected && model.store !== storeBefore && model.store.link == .live && model.snapshot.agents.count == 6,
               "picked=\(picked) session=\(model.endpoint.session) phase=\(model.sessionPhase) link=\(model.store.link) agents=\(model.snapshot.agents.count)")
        report("session chooser: the pick is remembered as a list of one name", memory() == ["fake-b"] && (defaults.array(forKey: key) as? [String]) == ["fake-b"], "saved=\(memory())")
        report("session chooser: the selection is the new session's (cleared, then chosen from its own agents), and the comparison is closed",
               model.selectedRef.map { model.snapshot.agent($0) != nil } == true && model.compareRef == nil, "selected=\(model.selectedRef?.description ?? "-")")
        model.setWindowVisible(true)   // macOS reports the test window covered when its Space is not shown, and the stream then waits (see `Diagnostics`)
        _ = await until { model.primary.state == .live }
        let observer = model.primary.processID.flatMap { ProcessProbe.arguments($0) } ?? []
        report("session chooser: the pane stream is the new session's (its observer was started for fake-b, not fake)",
               model.primary.state == .live && model.primary.paneID == model.streamPane(model.selectedRef) && observer.contains("fake-b") && !observer.contains("fake"), "state=\(model.primary.state) observer=\(observer.suffix(6))")
        report("session chooser: sending is off in the new session (the launch allowed fake only)", !model.writesEnabled && !model.client.writePolicy.allowsWrites(to: "fake-b"), "writes=\(model.writesEnabled)")
        report("session chooser: the message held for the old session was put back in the box, not delivered, and no receipt carried over",
               model.held == nil && model.compose == "session check: held" && model.controlReceipt(for: agents[2].id) == nil && !model.controls.hasPending, "held=\(String(describing: model.held)) compose=\(model.compose)")
        await wait(4)
        report("session chooser: nothing is delivered after the hold would have run out", model.held == nil, "held=\(String(describing: model.held))")
        model.compose = ""
        let asksRightAfter = model.openAsks.listed().isEmpty
        model.openAsks.apply(askFeed)
        let asksAfter = model.openAsks.listed().values.compactMap(\.herdr).sorted()
        report("session chooser: the asks of the old session are dropped at once, and the next answer is judged for the new one", asksBefore == ["fake"] && asksRightAfter && asksAfter == ["fake-b"],
               "before=\(asksBefore) rightAfter=\(asksRightAfter ? "none" : "some") after=\(asksAfter)")
        // The permission-prompt watch: a beat that was reading the old session's screens when the switch came must not put its answer in. One watch is moved to another session in the
        // middle of a slow beat, one is not (so the reader is shown to work).
        let prompt = "Do you want to allow Claude to fetch this content?\n\u{276F} 1. Yes\n  2. Yes, and don't ask again for example.invalid\n  3. No"
        let slow = PermissionPromptWatch(reader: { _ in Thread.sleep(forTimeInterval: 0.6); return prompt })
        let steady = PermissionPromptWatch(reader: { _ in prompt })
        slow.refresh(model.snapshot); steady.refresh(model.snapshot)
        slow.retarget(client: HerdrClient(endpoint: model.endpoint))
        _ = await until(10) { !steady.panes.isEmpty }
        await wait(1.5)
        report("session chooser: a permission-prompt beat that was reading when the session changed is dropped, and the watch starts clear", !steady.panes.isEmpty && slow.panes.isEmpty && slow.beats == 0,
               "steady=\(steady.panes.count) slow=\(slow.panes.count) slowBeats=\(slow.beats)")

        // 4. Sending turned on for fake-b is remembered for that session: it is not carried to another, and comes back with it.
        model.enableWrites()
        let onHere = model.writesEnabled
        model.compose = "second message"; model.send()
        let heldSecond = model.held?.phase == .held
        model.compose = "typed meanwhile"
        model.chooseSession("fake")
        let joined = model.held == nil && model.compose == "second message typed meanwhile" && model.toastDetail == "The message you were sending is back in the box"
        report("session chooser: a message held while new text is already in the box goes back in front of it, and the notice says so", heldSecond && joined, "held=\(heldSecond) compose=\(model.compose) detail=\(model.toastDetail ?? "-")")
        model.compose = ""
        _ = await until { model.store.link == .live && model.snapshot.agents.count == fakeAgents }
        let backOnFake = model.endpoint.session == "fake" && model.snapshot.agents.count == fakeAgents && memory() == ["fake"]
        model.chooseSession("fake-b"); _ = await until { model.store.link == .live && model.snapshot.agents.count == 6 }
        report("session chooser: switching back and forth (fake, fake-b) works, remembers the last pick, and sending turned on for a session comes back with that session",
               onHere && backOnFake && model.endpoint.session == "fake-b" && model.writesEnabled, "onHere=\(onHere) back=\(backOnFake) now=\(model.endpoint.session) writes=\(model.writesEnabled)")
        model.disableWrites()
        model.chooseSession("fake"); _ = await until { model.store.link == .live && model.snapshot.agents.count == fakeAgents }
        model.chooseSession("fake-b"); _ = await until { model.store.link == .live && model.snapshot.agents.count == 6 }
        report("session chooser: sending turned off for a session stays off when it comes back", !model.writesEnabled && model.endpoint.session == "fake-b", "writes=\(model.writesEnabled)")

        // 5. Picks that cannot be honoured change nothing.
        let ep = model.endpoint, st = model.store
        let stopped = model.chooseSession("idle"), option = model.chooseSession("-h"), spaced = model.chooseSession("a b")
        report("session chooser: a stopped session and names Conn cannot hand to Herdr are refused and change nothing",
               !stopped && !option && !spaced && model.endpoint == ep && model.store === st && memory() == ["fake-b"], "stopped=\(stopped) option=\(option) spaced=\(spaced)")
        SessionMemory.save([], to: defaults, key: key)
        let same = model.chooseSession("fake-b")
        report("session chooser: picking the session already shown does not reconnect, and counts as the pick to remember", same && model.store === st && memory() == ["fake-b"], "same=\(same) saved=\(memory())")

        // 6. Cmd+K: the other running session answers to "session" and to its name, and not otherwise.
        let noQuery = model.switcherSessions(matching: ""), bySession = model.switcherSessions(matching: "sess").map(\.name), byName = model.switcherSessions(matching: "fak").map(\.name)
        let none = model.switcherSessions(matching: "zz"), single = model.switcherSessions(matching: "f")
        report("session chooser: Cmd+K offers the other running session when asked for sessions or by name, never the shown one, the stopped one or on a bare letter",
               noQuery.isEmpty && bySession == ["fake"] && byName == ["fake"] && none.isEmpty && single.isEmpty, "none=\(noQuery.map(\.name)) sess=\(bySession) fak=\(byName) zz=\(none.map(\.name)) f=\(single.map(\.name))")

        // 7. Pictures of the connected state.
        var opened: [Bool] = []
        for (name, look) in [("light", ColorScheme.light), ("dark", .dark)] {
            model.appearance = look; model.mode = .herdr; await wait(1.0)
            await windowShot("session-1-status-bar-\(name).png")
            opened.append(await popoverShot("session-2-popover-\(name).png"))
        }
        report("session chooser: the status bar's session text (and the menu item, which sets the same flag) opens the chooser as a popover, in both appearances", opened == [true, true], "opened=\(opened)")
        model.mode = .agent

        // 8. The launch rule, with a stand-in list, from the state of a launch that has no session: the endpoint of no session and a store that does not run.
        func launch(_ listing: SessionListing, remembered: [String]?) async {
            _ = await until { !model.sessionListLoading }          // a reading the chooser started on its own must be over, or the launch rule's would not run
            model.letGoOfSession()
            if let r = remembered { SessionMemory.save(r, to: defaults, key: key) } else { defaults.removeObject(forKey: key) }
            model.sessionLister = { _ in listing }
            model.resolveSession()
            _ = await until { model.sessionPhase != .resolving }
            await wait(0.3)
        }
        await launch(rows([("old-one", false), ("another", false)]), remembered: ["gone-session"])
        report("session chooser: nothing running asks, says so, and names the session chosen last time",
               model.sessionPhase == .choosing(.noneRunning(gone: "gone-session")) && model.sessionReason?.title == "No Herdr session running" && model.endpoint.session.isEmpty && model.store.link == .connecting && model.snapshot.agents.isEmpty,
               "phase=\(model.sessionPhase) session='\(model.endpoint.session)' agents=\(model.snapshot.agents.count)")
        report("session chooser: the list shows the stopped sessions and none of them can be picked", model.sessionRows.map(\.name) == ["another", "old-one"] && model.sessionRows.allSatisfy { !$0.selectable }, "rows=\(model.sessionRows.map(\.name))")
        for (name, look) in [("light", ColorScheme.light), ("dark", .dark)] {
            model.appearance = look; model.mode = .herdr; await wait(1.0)
            await windowShot("session-3-none-running-\(name).png")
            _ = await popoverShot("session-4-none-running-popover-\(name).png")
        }

        await launch(rows([("fake", true), ("fake-b", true), ("idle", false)]), remembered: ["gone-session"])
        report("session chooser: several running and the remembered one gone asks, and says which one is gone",
               model.sessionPhase == .choosing(.several(gone: "gone-session")) && model.sessionReason?.title == "Session gone-session is not running", "phase=\(model.sessionPhase)")
        for (name, look) in [("light", ColorScheme.light), ("dark", .dark)] {
            model.appearance = look; model.mode = .herdr; await wait(1.0)
            await windowShot("session-5-several-\(name).png")
        }
        let rowsSeen = model.switcherSessions(matching: "")
        report("session chooser: with no session connected Cmd+K lists the running ones", rowsSeen.map(\.name) == ["fake", "fake-b"], "rows=\(rowsSeen.map(\.name))")

        await launch(.failed("The herdr command was not found"), remembered: nil)
        report("session chooser: a list that cannot be read asks with its own words", model.sessionPhase == .choosing(.listFailed("The herdr command was not found")) && model.sessionReason?.title == "Could not list Herdr sessions", "phase=\(model.sessionPhase)")
        model.appearance = .light; model.mode = .herdr; await wait(1.0)
        await windowShot("session-6-list-failed-light.png")

        // 9. The launch rule connects when it can: the session chosen last time, else the only running one; neither is remembered by the rule itself.
        await launch(rows([("fake", true), ("fake-b", true)]), remembered: ["fake-b"])
        _ = await until { model.store.link == .live }
        report("session chooser: the session chosen last time is opened when it is running", model.sessionPhase == .connected && model.endpoint.session == "fake-b" && model.snapshot.agents.count == 6, "phase=\(model.sessionPhase) session=\(model.endpoint.session)")
        await launch(rows([("fake", true), ("idle", false), ("old-one", false)]), remembered: ["old-one"])
        _ = await until { model.store.link == .live }
        report("session chooser: the only running session is opened when the remembered one is not, and the rule does not remember its own pick",
               model.sessionPhase == .connected && model.endpoint.session == "fake" && memory() == ["old-one"], "phase=\(model.sessionPhase) session=\(model.endpoint.session) saved=\(memory())")

        // 10. While asking, a new reading is judged by the same rule: a session that started since is picked up; a pick from the list connects.
        await launch(rows([("old-one", false)]), remembered: nil)
        let startedSince = rows([("fake-b", true), ("old-one", false)])
        model.sessionLister = { _ in startedSince }
        _ = await until { !model.sessionListLoading }
        model.refreshSessionList()
        _ = await until { model.sessionPhase == .connected }
        _ = await until { model.store.link == .live }
        report("session chooser: while asking, reading the list again picks up the one session that has started since", model.sessionPhase == .connected && model.endpoint.session == "fake-b", "phase=\(model.sessionPhase) session=\(model.endpoint.session)")
        await launch(rows([("fake", true), ("fake-b", true)]), remembered: nil)
        let fromAsking = model.chooseSession("fake")
        _ = await until { model.store.link == .live && model.snapshot.agents.count == fakeAgents }
        report("session chooser: a pick from the asking state connects and remembers it, and the chooser closes",
               fromAsking && model.sessionPhase == .connected && model.endpoint.session == "fake" && memory() == ["fake"] && !model.sessionChooserShown, "phase=\(model.sessionPhase) saved=\(memory())")

        // 11. The Herdr client pane (a stand-in client): a launch that waited attaches on the first pick; a running client follows a switch; a switch never starts one.
        await launch(rows([("fake", true), ("fake-b", true)]), remembered: nil)
        model.attachHerdrClient()                                  // a person's launch attaches the client at launch; with no session yet it waits
        await wait(0.5)
        let waited = !model.fallback.running
        model.chooseSession("fake")
        _ = await until { model.fallback.running }
        func screen() -> String { model.fallback.view.visibleRowsText(0..<4).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ") }
        _ = await until { screen().contains("session fake ") }
        report("session chooser: the launch's client attach waits while no session is connected, and starts on the first pick, on that session", waited && model.fallback.running && screen().contains("session fake "), "running=\(model.fallback.running) screen=\(screen().prefix(60))")
        model.chooseSession("fake-b")
        _ = await until(20) { model.fallback.running && screen().contains("session fake-b") }
        report("session chooser: a running Herdr client moves to the new session (it is stopped, then attached to it)", model.fallback.running && screen().contains("session fake-b") && model.endpoint.session == "fake-b", "running=\(model.fallback.running) screen=\(screen().prefix(60))")
        model.fallback.stop(); _ = await until(5) { !model.fallback.running }
        model.chooseSession("fake")
        _ = await until { model.endpoint.session == "fake" && model.store.link == .live }
        await wait(1)
        report("session chooser: a switch never starts a client that was not running", !model.fallback.running, "running=\(model.fallback.running)")

        report("session chooser: a launch on stand-ins keeps its remembered list under its own key and never touches the real one", key == SessionMemory.standInKey && (defaults.array(forKey: SessionMemory.defaultsKey) as? [String]) == realListBefore,
               "key=\(key) real=\(String(describing: defaults.array(forKey: SessionMemory.defaultsKey)))")
        await restore()
        report("session chooser: the check leaves Conn on session fake with the remembered choice as it found it",
               model.endpoint.session == "fake" && model.sessionPhase == .connected && (defaults.object(forKey: key) == nil) == (originalMemory == nil), "session=\(model.endpoint.session) saved=\(memory())")
        await SessionChooserMultiCheck.run(model: model, report: report, wait: wait)
    }
}
