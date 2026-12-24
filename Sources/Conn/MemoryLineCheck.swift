// `--ui-check` steps for the memory line in the status bar (README "The memory line in the status bar"):
//
//   CONN_UI_CHECK_ONLY=memory CONN_TEST_DEFAULTS=<name> ./run.sh --fixture --ui-check
//
// The pressure, the swap, the process table, the footprints and the clock are made up (a minute passes in a call), so the two-minute and thirty-minute rules are run in a moment and nothing depends
// on this Mac's real memory. The pane processes are asked of the stand-in Herdr through the real client (`fake.set_pid` names a pid for each pane), so the chain from the status bar to the socket is the
// real one. One step reads the kernel's real process table for a child this check starts itself (`/bin/sleep`, ended by this check). A picture of the status bar (`CONN_UI_CHECK_SHOT_DIR`) is read by eye.
import AppKit
import ConnCore
import os

@MainActor
enum MemoryLineCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let line = sock.readLine(timeout: 5), let reply = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return false }
        return reply["error"] == nil
    }

    static func run(model: AppModel, report said: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        func report(_ name: String, _ ok: Bool, _ detail: String = "") { said(name, ok, detail) }
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP the memory line (needs the stand-in Herdr)"); return }
        let GB: UInt64 = 1_073_741_824
        let watch = model.memoryLine
        let savedProviders = watch.providers, savedClock = watch.clock, savedWall = watch.wallClock
        let savedPrivacy = model.privacy
        defer { watch.providers = savedProviders; watch.clock = savedClock; watch.wallClock = savedWall; watch.reset(); model.privacy = savedPrivacy }
        watch.reset()
        // A scripted launch reads no real pressure or swap (a strip that came up mid-check would shift every later step): the readings it starts with are the quiet ones.
        report("a scripted launch's memory line starts from no pressure and no swap, not from this Mac's own readings", savedProviders.level() == .normal && savedProviders.swapUsed() == nil, "level=\(savedProviders.level())")

        // Four agents with made-up process trees: alpha 3.1 GB, beta 2.0 GB, gamma 1.4 GB, delta 0.5 GB. Herdr is asked for each pane's shell (the stand-in answers what `fake.set_pid` said).
        let agents = Array(model.snapshot.agents.prefix(4))
        guard agents.count == 4 else { report("the memory line: four agents to measure", false, "agents=\(agents.count)"); return }
        let shells: [Int32] = [1001, 1002, 1003, 1004]
        let named = zip(agents, shells).allSatisfy { fake(model, "fake.set_pid", ["pane_id": $0.pane, "pid": Int($1)]) }
        report("the stand-in Herdr is told each pane's shell", named)
        let table: [ProcessEdge] = [ProcessEdge(pid: 1001, ppid: 1), ProcessEdge(pid: 2001, ppid: 1001), ProcessEdge(pid: 2002, ppid: 2001),
                                    ProcessEdge(pid: 1002, ppid: 1), ProcessEdge(pid: 2003, ppid: 1002),
                                    ProcessEdge(pid: 1003, ppid: 1), ProcessEdge(pid: 2004, ppid: 1003),
                                    ProcessEdge(pid: 1004, ppid: 1)]
        let bytes: [Int32: UInt64] = [1001: GB / 2, 2001: GB, 2002: GB + GB / 10 + GB / 2, 1002: GB, 2003: GB, 1003: GB / 4, 2004: GB + GB * 15 / 100, 1004: GB / 2]
        // alpha = 0.5 + 1 + 1.6 = 3.1; beta = 2.0; gamma = 0.25 + 1.15 = 1.4; delta = 0.5
        let readOnly = (try? HerdrClient(endpoint: model.endpoint).paneProcess(agents[0].pane))?.shellPID == 1001
        report("the pane's shell is read through the real client from the stand-in Herdr, read-only", readOnly && !HerdrRequest.paneProcessInfo(pane: agents[0].pane).isWrite)

        var t = 0.0
        var level = MemoryLevel.normal
        var swap: UInt64? = 83 * GB / 10
        let herdrUp = OSAllocatedUnfairLock(initialState: true)      // the shell lookup runs off the main thread
        let client = HerdrClient(endpoint: model.endpoint)
        watch.clock = { t }
        watch.wallClock = { Date(timeIntervalSince1970: 1_800_000_000 + t) }
        watch.providers = MemoryLineWatch.Providers(
            level: { level }, swapUsed: { swap }, agents: { agents.map { ($0.pane, $0.name) } },
            paneShell: { id in herdrUp.withLock({ $0 }) ? (try? client.paneProcess(id))?.shellPID : nil },
            table: { table }, footprint: { bytes[$0] })
        func beat(at: Double) async { t = at; await watch.beat() }

        // 1. Not armed: a normal Mac costs nothing but the two readings. No sample, no line.
        for s in stride(from: 0.0, through: 60, by: 5) { await beat(at: s) }
        report("at normal pressure nothing is measured and no line shows", watch.line == nil && watch.samples == 0, "samples=\(watch.samples) beats=\(watch.beats)")

        // 2. Pressure warning: the line appears only after two minutes in a row, with the three biggest agents and the swap.
        level = .warning
        for s in stride(from: 65.0, through: 180, by: 5) { await beat(at: s) }
        let before = watch.line == nil && watch.samples == 0
        await beat(at: 185)
        let text = watch.line?.text ?? ""
        let sizes = agents.prefix(3).map { $0.name }
        let want = "Memory warning \u{b7} swap 8.3 GB \u{b7} biggest agents: \(sizes[0]) 3.1 GB, \(sizes[1]) 2.0 GB, \(sizes[2]) 1.4 GB"
        report("the line shows after two minutes of warning, with the swap and the three biggest agents in order (the fourth is left out)", before && text == want && watch.line?.reason == .warning && watch.samples == 1,
               "before=\(before) text=\(text) samples=\(watch.samples)")
        await beat(at: 205)
        let held = watch.samples == 1
        await beat(at: 215)
        report("the agents are measured again only every 30 seconds", held && watch.samples == 2, "samples=\(watch.samples)")
        await wait(0.8)
        if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent("memory-line-warning.png")) }

        // Privacy mode hides content for a shared screen: the strip keeps the reason and the swap and leaves the agents' names (and the sizes that count them) out.
        if let shown = watch.line {
            let open = watch.displayText(for: shown, privacy: false), hidden = watch.displayText(for: shown, privacy: true)
            let tipHidden = watch.tooltip(for: shown, privacy: true)
            let noName = agents.prefix(3).allSatisfy { !hidden.contains($0.name) && !tipHidden.contains($0.name) }
            report("with Privacy mode on the strip names no agent and its tooltip gives no sizes, and with it off it names them",
                   open == shown.text && hidden == "Memory warning \u{b7} swap 8.3 GB" && noName && !tipHidden.contains("GB") && !tipHidden.contains("measured"), "hidden=\(hidden) tip=\(tipHidden)")
            model.privacy = true
            await wait(0.8)
            if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent("memory-line-privacy.png")) }
            model.privacy = false
            await wait(0.3)
        } else { report("with Privacy mode on the strip names no agent", false, "no line") }

        // 3. Critical: red; the words follow the level. Then Herdr cannot be asked: the names go, the rest stays, and nothing is shown as an error.
        level = .critical
        await beat(at: 220)
        let critical = watch.line?.reason == .critical && (watch.line?.text.hasPrefix("Memory critical \u{b7} swap 8.3 GB") ?? false)
        await wait(0.5)
        if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent("memory-line-critical.png")) }
        herdrUp.withLock { $0 = false }
        await beat(at: 260)
        let noNames = watch.line?.text == "Memory critical \u{b7} swap 8.3 GB" && watch.line?.agents.isEmpty == true
        herdrUp.withLock { $0 = true }
        report("a critical level says so, and with Herdr unreachable the line loses the names and keeps the rest (no error)", critical && noNames, "text=\(watch.line?.text ?? "nil")")
        let tip = watch.line.map { watch.tooltip(for: $0) } ?? ""
        await beat(at: 300)
        let tip2 = watch.line.map { watch.tooltip(for: $0) } ?? ""
        report("the tooltip says what the agents hold together, when it was measured, and that Conn stops nothing", tip.contains("stops nothing") && tip2.contains("hold 6.5 GB together") && tip2.contains("measured at"), "tip=\(tip2)")

        // 4. Pressure ends: the line stays, eased, for thirty minutes, and goes after them.
        level = .normal
        swap = GB
        await beat(at: 400)
        let eased = watch.line?.reason == .eased && (watch.line?.text.hasPrefix("Memory pressure has eased") ?? false)
        await beat(at: 400 + 1799)
        let stillThere = watch.line != nil
        await beat(at: 400 + 1800)
        report("once the pressure ends the line stays for thirty minutes, eased, and then goes", eased && stillThere && watch.line == nil, "eased=\(eased) still=\(stillThere) after=\(String(describing: watch.line?.text))")

        // 5. Swap alone: above six gigabytes for ten minutes shows it, with normal pressure.
        swap = 7 * GB
        for s in stride(from: 2300.0, through: 2890, by: 30) { await beat(at: s) }
        let notYet = watch.line == nil
        await beat(at: 2900)
        report("swap above six gigabytes for ten minutes shows the line on its own", notYet && watch.line?.reason == .swap && (watch.line?.text.hasPrefix("Swap is high \u{b7} swap 7.0 GB") ?? false), "text=\(watch.line?.text ?? "nil")")
        watch.reset()
        await wait(0.3)

        // 6. The kernel's real process table: a child this check starts is in this process's tree, and its footprint can be read.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        var found = false, readable = false
        if (try? child.run()) != nil {
            for _ in 0..<50 where !found {
                found = ProcessTree(ProcessTable.read()).subtree(of: getpid()).contains(child.processIdentifier)
                if !found { await wait(0.1) }
            }
            readable = (ProcessUsage.read(child.processIdentifier)?.footprint ?? 0) > 0
            child.terminate()
            child.waitUntilExit()
        }
        report("the kernel's process table puts a real child under this process, and its footprint is readable", found && readable, "found=\(found) readable=\(readable)")
        // 7. Nothing was sent to any pane.
        let sentAnything = agents.contains { a in
            guard let sock = UnixLineSocket(path: model.endpoint.socketPath), sock.writeLine(["id": "check", "method": "fake.dump", "params": ["pane_id": a.pane]]), let line = sock.readLine(timeout: 5),
                  let reply = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let r = reply["result"] as? [String: Any] else { return true }
            sock.close()
            return !((r["sent"] as? [Any])?.isEmpty ?? false)
        }
        report("the memory line sent nothing to any pane", !sentAnything)
    }
}
