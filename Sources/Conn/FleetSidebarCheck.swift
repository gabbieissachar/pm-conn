// `--ui-check` steps for the fleet in the window (multi-machine slice H3b; README "Machines"), on stand-ins only: no ssh, no tunnel, no real Herdr.
//
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=fleet-sidebar ./run.sh --fixture --ui-check                          (one machine: it looks as before)
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=fleet-sidebar ./run.sh --fixture --fixture-machines 2 --ui-check
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=fleet-sidebar-write ./run.sh --fixture --fixture-machines 2 --ui-check      then, with the same NAME:
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=fleet-sidebar-read  ./run.sh --fixture --fixture-machines 2 --ui-check      (a real relaunch: the fold is kept)
//
// What it proves with one machine: no machine groups and a header that is the plain space count, no status segment, no menu line for a machine, no chip and no dimmed row, Cmd+1 to Cmd+9 as before.
// What it proves with two machines (`mac`, `mac2`): the presentation says chrome is on; the AGENTS rows carry the chip of the other machine and not the first's; Cmd+1 opens the first live
// row and Cmd+J skips a machine that is down; a space of the other machine opens its agent; the grouped SPACES list is as tall as whole rows, a machine's header being one, and its header counts the machines; the menu bar menu names a machine that is down; a machine whose stand-in stops is dimmed, last
// and unnumbered with "not reachable since", and its row and space open nothing but say why; the switcher finds the machine by name and the segments and popover say what the link is;
// folding a group is kept; the jump to another machine's agent opens the Agent view when it is on and the Herdr client view, with a true toast, when it is off. Pictures (`CONN_UI_CHECK_SHOT_DIR`) in both appearances.
import SwiftUI
import ConnCore

@MainActor
enum FleetSidebarCheck {
    private static func call(_ machine: Machine, _ method: String, _ params: [String: Any] = [:]) -> Bool {
        guard let sock = UnixLineSocket(path: machine.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "fleet-sidebar-check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    private static func usable(_ model: AppModel) -> Bool {
        model.config.fixture && model.machines.count > 1 && model.machines[1].kind == .standIn
    }

    /// Scroll the sidebar's longest list (AGENTS) to its end, so a picture shows the rows of a machine that is down, which come last.
    private static func scrollAgentsToEnd() {
        func scrollViews(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
        guard let root = Capture.mainWindow()?.contentView else { return }
        let side = scrollViews(root).filter { $0.convert($0.bounds, to: nil).minX < 260 && ($0.documentView?.frame.height ?? 0) > 200 }
        guard let sv = side.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }), let doc = sv.documentView else { return }
        let y = doc.isFlipped ? max(0, doc.frame.height - sv.contentView.bounds.height) : 0
        sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
    }

    private static func shot(_ name: String, model: AppModel, wait: (Double) async -> Void, agentsEnd: Bool = false) async {
        guard let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        if agentsEnd { scrollAgentsToEnd(); await wait(0.4) }
        for dark in [false, true] {
            model.appearance = dark ? .dark : .light
            await wait(0.6)
            await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent("fleet-sidebar-\(name)-\(dark ? "dark" : "light").png"))
        }
        model.appearance = nil
    }

    /// A picture of a small view of its own (a popover cannot be seen in a window picture).
    private static func card<V: View>(_ name: String, _ view: V, model: AppModel, wait: (Double) async -> Void) async {
        guard let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        for dark in [false, true] {
            model.appearance = dark ? .dark : .light
            await wait(0.4)
            Capture.render(view.environmentObject(model).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light),
                           to: URL(fileURLWithPath: d).appendingPathComponent("fleet-sidebar-\(name)-\(dark ? "dark" : "light").png"))
        }
        model.appearance = nil
    }

    static func writeLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard usable(model) else { print("ui-check: SKIP the fleet sidebar write step (needs --fixture --fixture-machines 2)"); return }
        let id = model.machines[1].id
        if !model.collapsedMachines.isEmpty { model.toggleFold(model.machines[1].id) }       // start from unfolded
        model.toggleFold(id)
        report("folding a machine's group is saved as its id", model.collapsedMachines == [id] && MachineFolds.load(from: AppModel.defaults) == [id] && AppModel.defaults.array(forKey: MachineFolds.defaultsKey) as? [String] == [id.rawValue],
               "folded=\(model.collapsedMachines.map(\.rawValue)) saved=\(String(describing: AppModel.defaults.array(forKey: MachineFolds.defaultsKey)))")
    }

    static func readLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard usable(model) else { print("ui-check: SKIP the fleet sidebar read step (needs --fixture --fixture-machines 2)"); return }
        let id = model.machines[1].id
        await wait(1)
        let groups = model.presentation().groups { model.machine($0)?.shownSnapshot.workspaces ?? [] }
        report("a relaunch finds the folded group folded", model.collapsedMachines == [id] && groups.map(\.collapsed) == [false, true], "folded=\(model.collapsedMachines.map(\.rawValue)) groups=\(groups.map(\.collapsed))")
        model.toggleFold(id)
        report("unfolding it removes the saved key", model.collapsedMachines.isEmpty && AppModel.defaults.object(forKey: MachineFolds.defaultsKey) == nil, "saved=\(String(describing: AppModel.defaults.object(forKey: MachineFolds.defaultsKey)))")
    }

    private static func oneMachine(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let saved = (mode: model.mode, selected: model.selectedRef)
        defer { model.mode = saved.mode; if let r = saved.selected { model.highlight(r) } }
        let p = model.presentation()
        let shown: (MachineID) -> [Workspace] = { model.machine($0)?.shownSnapshot.workspaces ?? [] }
        let spaces = model.snapshot.workspaces.count, header = p.spacesCount(workspaces: shown)
        report("with one machine the SPACES list has no machine groups and its header is the space count alone",
               !p.showsChrome && p.groups(workspaces: shown).isEmpty && spaces > 0 && header == "\(spaces)", "header=\(header) spaces=\(spaces)")
        report("with one machine there is no status segment and no menu line for a machine", p.segments.isEmpty && p.unreachable.isEmpty, "segments=\(p.segments.map(\.label)) lines=\(p.unreachable.map(\.rawValue))")
        let asks = model.openAsks.visible()
        let rows = p.agentRows(asks: asks)
        let numbered: [Int?] = rows.indices.map { $0 < 9 ? $0 + 1 : nil }
        report("with one machine no row has a chip or is dimmed, and the first nine are numbered in that machine's own order",
               !rows.isEmpty && rows.allSatisfy { $0.chip == nil && !$0.dimmed && $0.note == nil } && rows.map(\.agent) == model.snapshot.prioritized(asks: asks)
                   && rows.map(\.shortcut) == numbered,
               "chips=\(rows.compactMap(\.chip)) dimmed=\(rows.filter(\.dimmed).count) shortcuts=\(rows.map { $0.shortcut.map(String.init) ?? "-" })")
        model.selectNth(0); await wait(0.4)
        report("with one machine Cmd+1 opens the first row", model.selectedRef == rows.first?.agent.id, "selected=\(model.selectedRef?.description ?? "-") first=\(rows.first?.agent.id.description ?? "-")")
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard usable(model) else {
            if model.config.fixture && model.machines.count == 1 { await oneMachine(model: model, report: report, wait: wait) }
            else { print("ui-check: SKIP the fleet sidebar (needs a launch with --fixture)") }
            return
        }
        let first = model.primaryMachine, second = model.machines[1]
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func ref(_ m: Machine, _ pane: String) -> AgentRef { AgentRef(machine: m.id, pane: pane) }
        let saved = (mode: model.mode, agentView: model.agentViewEnabled, sidebar: model.sidebarVisible, folds: model.collapsedMachines)
        defer { model.mode = saved.mode; model.agentViewEnabled = saved.agentView; model.sidebarVisible = saved.sidebar; model.collapsedMachines = saved.folds; model.appearance = nil }
        model.sidebarVisible = true; model.collapsedMachines = []
        model.disableWrites(second.id)      // a choice an earlier run remembered would be back on at launch
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }

        let bothUp = await until { model.fleet.takingPart.count == 2 && model.fleet.member(second.id)?.snapshot.agents.count == 4 }
        let p = model.presentation()
        report("two machines are up and the window shows machine chrome", bothUp && p.showsChrome && p.segments.map(\.level) == [.up, .up], "up=\(bothUp) chrome=\(p.showsChrome) segments=\(p.segments.map(\.label))")

        // The AGENTS rows: chip on the other machine's rows only; the first nine are numbered.
        let rows = p.agentRows(asks: model.openAsks.visible())
        report("a row of the other machine carries its chip and a row of the first machine does not",
               !rows.isEmpty && rows.allSatisfy { $0.chip == ($0.agent.machine == first.id ? nil : second.label) } && rows.contains { $0.chip != nil },
               "chips=\(rows.map { $0.chip ?? "-" })")
        report("the live rows are numbered from 1 in the order Cmd+1 uses", rows.compactMap(\.shortcut) == Array(1...min(9, rows.count)) && rows.prefix(min(9, rows.count)).map(\.agent.id) == Array(model.agentOrder.prefix(9).map(\.id)),
               "shortcuts=\(rows.map { $0.shortcut.map(String.init) ?? "-" })")
        model.selectNth(0); await wait(0.4)
        report("Cmd+1 opens the first row of the one order, on whichever machine it is", model.selectedRef == rows.first?.agent.id, "selected=\(model.selectedRef?.description ?? "-") first=\(rows.first?.agent.id.description ?? "-")")

        // A space of the other machine opens its agent; the machine is part of the address.
        model.select(ref(first, "w01:p1")); await wait(0.3)
        let space = model.machine(second.id)?.shownSnapshot.workspaces.first
        if let space = space { model.sidebarOpenWorkspace(space.id, on: second.id) }
        await wait(0.4)
        report("a click on a space of the other machine selects an agent of that machine and its space", space != nil && model.selectedRef?.machine == second.id && model.selectedWorkspaceID == space?.id,
               "space=\(space?.id ?? "-") selected=\(model.selectedRef?.description ?? "-") workspace=\(model.selectedWorkspaceID ?? "-")")

        // The grouped list is as tall as whole rows, and a header is as tall as a row, so it stays whole rows when scrolled.
        func hostedHeight(_ view: some View) -> Double {
            NSHostingView(rootView: view.environmentObject(model).frame(width: 250)).fittingSize.height
        }
        func listHeight(_ groups: [FleetGroup]) -> Double {
            hostedHeight(FleetSpacesList(groups: groups, selected: model.selectedRef, selectedWorkspaceID: model.selectedWorkspaceID, privacy: false))
        }
        let groups = p.groups { model.machine($0)?.shownSnapshot.workspaces ?? [] }
        let height = listHeight(groups)
        let headerHeight = groups.first.map { hostedHeight(MachineGroupHeader(group: $0) {}) } ?? 0
        report("a machine's header in the grouped SPACES list is as tall as a space's row", abs(headerHeight - SidebarLayout.spaceRowHeight) < 0.5, "header=\(headerHeight) row=\(SidebarLayout.spaceRowHeight)")
        // 6 spaces here and 1 on the other, 207 points to fill: five rows of 40 with 1 between them are 204, and a sixth does not fit.
        report("the grouped SPACES list has a header per machine and is exactly five whole rows tall", groups.count == 2 && groups.map(\.id) == [first.id, second.id] && abs(height - 204) < 0.5,
               "groups=\(groups.map { "\($0.id.rawValue):\($0.workspaces.count)" }) height=\(height) want=204")

        let header = p.spacesCount { model.machine($0)?.shownSnapshot.workspaces ?? [] }
        let spaces = first.shownSnapshot.workspaces.count + second.shownSnapshot.workspaces.count
        report("the SPACES header counts the spaces of both machines and says there are two", header == "\(spaces) \u{00b7} 2 machines", "header=\(header) spaces=\(spaces)")

        // Folding is kept (a relaunch is `fleet-sidebar-write` and `fleet-sidebar-read`).
        model.toggleFold(first.id)
        let folded = model.presentation().groups { model.machine($0)?.shownSnapshot.workspaces ?? [] }
        let foldedHeight = listHeight(folded)
        // Two headers and the other machine's one space are three rows of 40 with 1 between them: 122.
        report("folding a machine leaves its header only and keeps its id", folded.map(\.collapsed) == [true, false] && abs(foldedHeight - 122) < 0.5 && MachineFolds.load(from: AppModel.defaults) == [first.id],
               "height=\(foldedHeight) want=122 saved=\(MachineFolds.load(from: AppModel.defaults).map(\.rawValue))")
        model.toggleFold(first.id)
        report("unfolding it removes the saved id", model.collapsedMachines.isEmpty && AppModel.defaults.object(forKey: MachineFolds.defaultsKey) == nil, "")

        // The switcher finds the machine by name.
        let sw = model.presentation()
        let byName = sw.agentRows().filter { sw.matches($0.agent, spaceLabel: model.spaceLabel(for: $0.agent), query: second.id.rawValue) }
        report("typing the machine's name in the switcher lists that machine's agents and no other", !byName.isEmpty && byName.allSatisfy { $0.agent.machine == second.id } && byName.count == model.fleet.member(second.id)!.snapshot.agents.count,
               "found=\(byName.map(\.agent.id.description))")

        // The segments and the popover.
        let seg = sw.segments
        report("one status segment per machine, the first machine first, all up", seg.map(\.id) == [first.id, second.id] && seg.allSatisfy { $0.level == .up && !$0.worst }, "segments=\(seg.map { "\($0.label):\($0.level)" })")
        report("the other machine says it does not send", model.machine(second.id)?.client.writePolicy.allowsWrites(to: ref(second, "w01:p1"), session: second.endpoint.session) == false, "")

        // The jump: the Agent view when it is on, the Herdr client view (with a toast that is true) when it is off.
        model.agentViewEnabled = true; model.mode = .herdr; model.toastText = nil
        model.select(ref(second, "w01:p2"), via: .quickSwitcher); await wait(0.3)
        report("with the Agent view on, a jump to the other machine's agent opens the Agent view, from Cmd+K too, with no toast", model.mode == .agent && model.selectedRef == ref(second, "w01:p2") && model.toastText == nil,
               "mode=\(model.mode.rawValue) toast=\(model.toastText ?? "-")")
        model.select(ref(first, "w01:p1")); await wait(0.3)
        model.agentViewEnabled = false; model.mode = .agent; model.toastText = nil
        model.select(ref(second, "w01:p2"), via: .other); await wait(0.3)
        report("with the Agent view off, the jump opens the Herdr client view and the toast names it and the way out",
               model.mode == .herdr && model.selectedRef == ref(second, "w01:p2") && (model.toastText ?? "").contains("Herdr client view") && (model.toastDetail ?? "").contains("Agent view"),
               "mode=\(model.mode.rawValue) toast=\(model.toastText ?? "-") detail=\(model.toastDetail ?? "-")")
        model.select(ref(first, "w01:p1")); await wait(0.3)
        model.agentViewEnabled = true; model.mode = .agent; model.toastText = nil
        model.select(ref(first, "w01:p1")); await wait(0.3)

        // Pictures with both machines up.
        model.switcherQuery = ""
        await shot("up", model: model, wait: wait)
        model.showSwitcher = true; model.switcherQuery = second.id.rawValue; await wait(0.5)
        await shot("switcher", model: model, wait: wait)
        model.showSwitcher = false; model.switcherQuery = ""
        if let w = seg.first(where: { $0.id == second.id }) { await card("popover-up", MachinePopover(machine: second, segment: w).frame(width: 300), model: model, wait: wait) }

        // The skipped entries are shown once.
        let savedList = model.machineList
        model.machineList = MachineList(entries: savedList.entries, problems: ["links.json entry 2 (old): the ssh alias is not allowed", "links.json entry 3 (new): it has no machine id"])
        let notice = model.presentation().problemsNotice(model.machineProblems)
        report("skipped links-file entries are counted in the status bar's notice", notice == "2 skipped", "notice=\(notice ?? "-")")
        await card("problems", MachineProblemsList(problems: model.machineProblems), model: model, wait: wait)
        model.machineList = savedList

        // Machine 2 goes away: dimmed, last, unnumbered, and it opens nothing.
        let restartBin = ProcessInfo.processInfo.environment["CONN_FAKE_HERDR"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        guard let restartBin = restartBin, let socketDir = model.config.socketDir else {
            print("ui-check: info the stop and restart steps need CONN_FAKE_HERDR (run.sh sets it for --fixture); skipped")
            return
        }
        model.select(ref(first, "w01:p1")); await wait(0.3)
        _ = call(second, "fake.quit")
        let gone = await until(15) { !model.fleet.isTakingPart(second.id) }
        await wait(0.6)
        let down = model.presentation()
        let downRows = down.agentRows(asks: model.openAsks.visible())
        let liveCount = downRows.filter { !$0.dimmed }.count
        report("a machine that stopped answering is dimmed, last and unnumbered, and its rows say not reachable",
               gone && down.isDown(second.id) && !downRows.isEmpty && downRows.suffix(from: liveCount).allSatisfy { $0.dimmed && $0.shortcut == nil && $0.agent.machine == second.id && ($0.note ?? "").hasPrefix("not reachable") }
                   && downRows.prefix(liveCount).allSatisfy { !$0.dimmed && $0.agent.machine == first.id },
               "rows=\(downRows.map { "\($0.agent.id.description)\($0.dimmed ? " dim" : "") \($0.shortcut.map(String.init) ?? "-")" }) notes=\(downRows.compactMap(\.note))")
        report("it says since when it last answered", second.lastSeen != nil && (downRows.last?.note ?? "") == FleetPresentation.notReachable(since: second.lastSeen), "lastSeen=\(String(describing: second.lastSeen)) note=\(downRows.last?.note ?? "-")")
        report("the status segment of a machine that is down is the worst one, once", down.segments.map(\.level) == [.up, .down] && down.segments.map(\.worst) == [false, true], "segments=\(down.segments.map { "\($0.label):\($0.level):\($0.worst)" })")
        // Cmd+J and the numbered keys never target it.
        model.jumpToNextWaiting(); await wait(0.3)
        let before = model.selectedRef
        model.openAgentRow(downRows.last!.agent); await wait(0.3)
        report("a click on a row of the machine that is down opens nothing and says why", model.selectedRef == before && model.selectedRef?.machine != second.id && (model.toastText ?? "").contains("not reachable"), "toast=\(model.toastText ?? "-") selected=\(model.selectedRef?.description ?? "-")")
        model.toastText = nil
        if let w = model.machine(second.id)?.shownSnapshot.workspaces.first { model.sidebarOpenWorkspace(w.id, on: second.id) }
        await wait(0.3)
        report("a click on a space of the machine that is down opens nothing and says why", model.selectedRef == before && (model.toastText ?? "").contains("not reachable"), "toast=\(model.toastText ?? "-")")
        let groupsDown = down.groups { model.machine($0)?.shownSnapshot.workspaces ?? [] }
        report("its group is dimmed and carries the time", groupsDown.map(\.dimmed) == [false, true] && (groupsDown[1].note ?? "").hasPrefix("since "), "note=\(groupsDown.last?.note ?? "-")")
        let menuLines = down.unreachable.map { down.whyCannotOpen($0) }
        report("the menu bar menu has one line, for the machine that is down, with since when",
               down.unreachable == [second.id] && menuLines.first?.range(of: "^\(second.label) is not reachable since [0-9]{2}:[0-9]{2}$", options: .regularExpression) != nil, "lines=\(menuLines)")
        await ControlCheck.shotMenu(model, "fleet-sidebar-menu-down.png")
        await shot("down", model: model, wait: wait, agentsEnd: true)
        model.showSwitcher = true; model.switcherQuery = second.id.rawValue; await wait(0.5)
        await shot("switcher-down", model: model, wait: wait)
        model.showSwitcher = false; model.switcherQuery = ""
        if let w = down.segments.first(where: { $0.id == second.id }) { await card("popover-down", MachinePopover(machine: second, segment: w).frame(width: 300), model: model, wait: wait) }

        // It comes back.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: restartBin)
        proc.arguments = ["serve", "--dir", socketDir, "--session", second.endpoint.session, "--agents", "4"]
        proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
        try? proc.run()
        // The `fleet` check runs after this one in the same launch and starts from a machine that is up: leave the stand-in running for it (it stops it with `fake.quit` itself). Run alone, this check ends it.
        let only = (ProcessInfo.processInfo.environment["CONN_UI_CHECK_ONLY"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let fleetFollows = only.isEmpty || only.contains("fleet")
        defer { if !fleetFollows { _ = call(second, "fake.quit"); proc.terminate() } }
        let back = await until(40) { model.fleet.isTakingPart(second.id) && model.fleet.member(second.id)?.snapshot.agents.count == 4 }
        let again = model.presentation().agentRows()
        report("when it answers again its rows are live, numbered and not dimmed", back && again.allSatisfy { !$0.dimmed } && second.lastSeen == nil, "back=\(back) dimmed=\(again.filter(\.dimmed).count) lastSeen=\(String(describing: second.lastSeen))")
    }
}
