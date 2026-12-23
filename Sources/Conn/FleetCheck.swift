// `--ui-check` steps for the fleet (multi-machine slice H3a; README "Machines"), on stand-ins only: no ssh, no tunnel, no real Herdr.
//
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=fleet ./run.sh --fixture --fixture-machines 2 --ui-check
//
// `run.sh` serves the second machine (`fake-m2`, four agents) beside the first (`fake`, many agents); both hold the pane ids `w01:p1` and `w01:p2`. What it proves: one order for both machines
// (needs you first), a selection that names the machine as well as the pane, a state change on one machine that moves its row, the count and the Cmd+J target that cover both, and a machine whose stand-in
// is stopped that leaves the order within seconds while the other does not move, takes no part in a shortcut or a count, and comes back when it is served again. Sending is off for the other machine
// until it is turned on for it (`FleetSendingCheck`, run from here).
import SwiftUI
import ConnCore

@MainActor
enum FleetCheck {
    static func call(_ machine: Machine, _ method: String, _ params: [String: Any] = [:]) -> [String: Any]? {
        guard let sock = UnixLineSocket(path: machine.endpoint.socketPath) else { return nil }
        defer { sock.close() }
        guard sock.writeLine(["id": "fleet-check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5), reply["error"] == nil else { return nil }
        return reply
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.machines.count > 1, let second = model.machines.dropFirst().first, second.kind == .standIn else {
            print("ui-check: SKIP the fleet (needs a launch with --fixture --fixture-machines 2)"); return
        }
        let first = model.primaryMachine
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func ref(_ m: Machine, _ pane: String) -> AgentRef { AgentRef(machine: m.id, pane: pane) }
        func setState(_ m: Machine, _ pane: String, _ state: String) { _ = call(m, "fake.set_state", ["pane_id": pane, "state": state]) }
        /// The four agents of the scouts' sequence, in the order the list shows them.
        func four() -> [String] {
            let want: Set<AgentRef> = [ref(first, "w01:p1"), ref(first, "w01:p2"), ref(second, "w01:p1"), ref(second, "w01:p2")]
            return model.fleet.rows.filter { want.contains($0.id) }.map { "\($0.id) \($0.state.rawValue)" }
        }
        let savedMode = model.mode
        model.disableWrites(second.id)      // an earlier run of the sending steps in the same test settings may have left a choice
        // This Mac's id comes from its machine file, so the first machine is not always `mac`; the second is always the stand-in `mac2`.
        let a = first.id.rawValue, b = second.id.rawValue

        let bothUp = await until { model.fleet.takingPart.count == 2 && model.fleet.member(second.id)?.snapshot.agents.count == 4 }
        report("both machines are up and in the fleet", bothUp && model.machines.map(\.id.rawValue) == [first.id.rawValue, second.id.rawValue],
               "machines=\(model.machines.map(\.id.rawValue)) taking part=\(model.fleet.takingPart.map(\.id.rawValue)) agents=\(model.fleet.members.map { $0.snapshot.agents.count })")
        report("the two machines hold the same pane ids as two different agents",
               model.fleet.agent(ref(first, "w01:p1")) != nil && model.fleet.agent(ref(second, "w01:p1")) != nil && ref(first, "w01:p1") != ref(second, "w01:p1"),
               "first=\(model.fleet.agent(ref(first, "w01:p1"))?.id.description ?? "-") second=\(model.fleet.agent(ref(second, "w01:p1"))?.id.description ?? "-")")

        // The sequence of the scouts' run: both live, one order, needs you first.
        setState(second, "w01:p1", "blocked"); setState(first, "w01:p1", "working")
        setState(second, "w01:p2", "working"); setState(first, "w01:p2", "idle")
        let expected1 = ["\(b)/w01:p1 blocked", "\(a)/w01:p1 working", "\(b)/w01:p2 working", "\(a)/w01:p2 idle"]
        let ordered = await until { four() == expected1 }
        report("one order for both machines: needs you first, then working (ties by machine), then idle", ordered, "\(four())")
        if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] {
            model.sidebarVisible = true
            if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }
            await wait(0.5)
            await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent("fleet-order.png"))
        }

        // A selection names the machine too.
        model.select(ref(second, "w01:p1")); await wait(0.4)
        report("selecting mac2/w01:p1 selects that agent and not mac/w01:p1", model.selectedRef == ref(second, "w01:p1") && model.selectedAgent?.machine == second.id && model.selectedMachine === second,
               "selected=\(model.selectedRef?.description ?? "-") machine=\(model.selectedMachine.id)")
        model.select(ref(first, "w01:p1")); await wait(0.4)
        report("selecting mac/w01:p1 moves the selection back to the first machine", model.selectedRef == ref(first, "w01:p1") && model.selectedMachine === first, "selected=\(model.selectedRef?.description ?? "-")")

        // The Agent view shows the other machine's pane as text, read through that machine's own client.
        model.agentViewEnabled = true; model.mode = .agent
        model.select(ref(second, "w01:p2")); await wait(0.4)
        let live = await until { model.primary.state == .live && model.primary.paneID == "w01:p2" }
        report("the other machine's agent shows its pane as text, and the first machine's source is not used for it",
               live && model.paneSlotMachine[.primary] == second.id, "state=\(model.primary.state) pane=\(model.primary.paneID ?? "-") slot=\(model.paneSlotMachine[.primary]?.rawValue ?? "-")")
        model.select(ref(first, "w01:p2")); await wait(0.4)
        report("back on the first machine the pane slot reads that machine again", model.paneSlotMachine[.primary] == first.id, "slot=\(model.paneSlotMachine[.primary]?.rawValue ?? "-")")

        // The machine a row names (the chip's text) and the write policy.
        report("a row of the other machine carries its id as a suffix and a row of the first does not",
               model.machineSuffix(for: model.fleet.agent(ref(second, "w01:p1"))!) == b && model.machineSuffix(for: model.fleet.agent(ref(first, "w01:p1"))!) == nil, "")
        // The compose bar, the access badge and the answer strip follow the selected agent's machine: sending is on for the first machine here (`--write`) and off for the other.
        model.select(ref(second, "w01:p1")); await wait(0.3)
        let otherOff = !model.selectedWritesEnabled && model.selectedMachine === second
        model.select(ref(first, "w01:p1")); await wait(0.3)
        report("with an agent of the other machine selected the UI reads sending as off, and as on for the first machine's agent", otherOff && model.selectedWritesEnabled == model.writesEnabled && model.selectedMachine === first,
               "other off=\(otherOff) first=\(model.selectedWritesEnabled) session=\(model.writesEnabled)")
        var refused = false
        do { try second.client.sendInput(pane: "w01:p1", text: "x") } catch HerdrError.writeRefused { refused = true } catch {}
        report("sending is off for the other machine: Conn's own policy refuses a write before any request leaves", refused && !model.writesEnabled(for: ref(second, "w01:p1")), "refused=\(refused)")

        // A state change on one machine moves its row; the count covers both machines.
        let before = model.needYouCount
        setState(first, "w01:p2", "blocked")
        let moved = await until { four() == ["\(a)/w01:p2 blocked", "\(b)/w01:p1 blocked", "\(a)/w01:p1 working", "\(b)/w01:p2 working"] }
        report("a state change on one machine moves its row in the one order", moved, "\(four())")
        setState(second, "w01:p3", "blocked")
        let counted = await until { model.needYouCount > before }
        report("the needs-you count and the Dock badge cover both machines", counted && model.needYouCount == before + 1 && NSApp.dockTile.badgeLabel == "\(model.waiting.count)",
               "before=\(before) now=\(model.needYouCount) badge=\(NSApp.dockTile.badgeLabel ?? "nil") waiting=\(model.waiting.count)")
        setState(first, "w01:p2", "idle"); setState(second, "w01:p3", "idle")
        _ = await until { four() == expected1 }

        await FleetSendingCheck.run(model: model, second: second, report: report, wait: wait)

        // Machine 2 goes away: within seconds only machine 1's rows remain, in the order they had.
        let firstRowsBefore = model.fleet.rows.filter { $0.machine == first.id }.map(\.id)
        model.select(ref(second, "w01:p1")); await wait(0.3)
        let t0 = Date()
        let restartBin = ProcessInfo.processInfo.environment["CONN_FAKE_HERDR"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        guard let restartBin = restartBin, let socketDir = model.config.socketDir else {
            print("ui-check: info the stop and restart steps need CONN_FAKE_HERDR (run.sh sets it for --fixture); skipped")
            model.mode = savedMode
            return
        }
        _ = call(second, "fake.quit")
        let gone = await until(15) { !model.fleet.isTakingPart(second.id) }
        let took = Date().timeIntervalSince(t0)
        report("a machine whose stand-in stopped leaves the order within seconds", gone && took < 8, String(format: "gone=%@ after %.1f s, link=%@", "\(gone)", took, "\(second.link)"))
        report("the other machine's rows did not move", model.fleet.rows.map(\.id) == firstRowsBefore && model.fleet.rows.allSatisfy { $0.machine == first.id }, "rows=\(model.fleet.rows.count) expected=\(firstRowsBefore.count)")
        report("a down machine takes part in no count and no shortcut",
               model.waiting.allSatisfy { $0.machine == first.id } && model.agentOrder.allSatisfy { $0.machine == first.id }
                   && !model.waitingTargets.contains(.herdr(ref(second, "w01:p1"))) && model.needYouCount == model.fleet.needsYouCount(asks: model.openAsks.visible()),
               "waiting=\(model.waiting.map(\.id.description)) targets=\(model.waitingTargets.count)")
        model.jumpToNextWaiting(); await wait(0.3)
        report("Cmd+J skips the down machine", model.selectedRef?.machine == first.id, "selected=\(model.selectedRef?.description ?? "-")")

        // It comes back when it is served again.
        do {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: restartBin)
            p.arguments = ["serve", "--dir", socketDir, "--session", second.endpoint.session, "--agents", "4"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run()
            defer { _ = call(second, "fake.quit"); p.terminate() }       // the stand-in is gone again whatever a step said
            let back = await until(40) { model.fleet.isTakingPart(second.id) && model.fleet.member(second.id)?.snapshot.agents.count == 4 }
            report("the machine comes back with its agents when it is served again", back, "taking part=\(model.fleet.takingPart.map(\.id.rawValue)) link=\(second.link)")
            report("its rows are in the one order again", model.fleet.rows.contains { $0.machine == second.id } && model.fleet.rows.count == firstRowsBefore.count + 4, "rows=\(model.fleet.rows.count)")
        }
        model.mode = savedMode
    }
}
