import Testing
import Foundation
import AppKit
import ConnCore
@testable import ConnTerminal

/// The embedded client bake-off (ROADMAP N4) and, in run B, the N5 checks that need the app's own host, lock filter and attach rule, against a real Herdr lab session.
///
/// It is skipped unless `tools/herdr-client-lab/run-lab.sh` sets `CONN_HERDR_LAB_BAKEOFF_SESSION` to a session called `fm-lab-...` that the firstmate lab helper made (any other name is
/// refused), `CONN_HERDR_LAB_BAKEOFF_HELPER` to that helper, `CONN_HERDR_LAB_BAKEOFF_LOGS` to the folder the 30 stand-ins write their window-size logs in, and
/// `CONN_HERDR_LAB_BAKEOFF_PANES` to `label=pane id,...`. Do not run it by hand. It is headless: no terminal view is put in a window.
///
/// Safety, as the owner settled it at the plan review: the lab session is made and removed only by the helper; every Herdr call except the client itself goes through the helper's
/// `run`; the client is started as `herdr session attach <lab session>` with the lab name as the explicit argument and no HERDR_SESSION in its environment (as `HerdrClientLabTests`
/// does) and every client is stopped before the suite ends; no real agent exists in the lab and no input goes to one (the stand-ins are `lab-screen.py` scripts). Each fact is printed
/// as a `lab:` line for run-lab.sh to collect.
enum BakeoffLab {
    static let env = ProcessInfo.processInfo.environment
    static var requested: Bool { env["CONN_HERDR_LAB_BAKEOFF_SESSION"] != nil }
    static var session: String? {
        guard let s = env["CONN_HERDR_LAB_BAKEOFF_SESSION"], s.range(of: "^fm-lab-[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { return nil }
        return s
    }
    static var helper: String? { env["CONN_HERDR_LAB_BAKEOFF_HELPER"] }
    static var logs: String { env["CONN_HERDR_LAB_BAKEOFF_LOGS"] ?? "" }
    static var run: String { env["CONN_HERDR_LAB_BAKEOFF_RUN"] ?? "A" }
    static var tools: String { env["CONN_HERDR_LAB_BAKEOFF_TOOLS"] ?? "" }
    static var runA: Bool { requested && run == "A" }
    static var runB: Bool { requested && run == "B" }
    static var panes: [String: String] {
        var out: [String: String] = [:]
        for pair in (env["CONN_HERDR_LAB_BAKEOFF_PANES"] ?? "").split(separator: ",") {
            let p = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if p.count == 2 { out[p[0]] = p[1] }
        }
        return out
    }
    /// The 30 stand-in agents of the fleet: W01-T1 ... W10-T3.
    static var fleetLabels: [String] { (1...10).flatMap { w in (1...3).map { t in String(format: "W%02d-T%d", w, t) } } }
}

/// What one lab run needs, in one place: the helper, the session, the stand-ins' logs and the pty-level driving of the client.
@MainActor final class BakeoffRig {
    let session: String
    let helper: String
    let logs: String
    let panes: [String: String]
    let endpoint: HerdrEndpoint
    let reader: HerdrClient
    let scratch: URL
    var clients: [FallbackTerminalController] = []

    init() throws {
        session = try #require(BakeoffLab.session, "CONN_HERDR_LAB_BAKEOFF_SESSION must name a session called fm-lab-...")
        helper = try #require(BakeoffLab.helper, "CONN_HERDR_LAB_BAKEOFF_HELPER is not set")
        logs = BakeoffLab.logs
        panes = BakeoffLab.panes
        endpoint = HerdrEndpoint(session: session)
        reader = HerdrClient(endpoint: endpoint)
        scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-lens-bakeoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try #require(endpoint.binaryPath != nil, "no herdr executable found")
    }

    func say(_ s: String) { print("lab: \(s)"); fflush(stdout) }

    static func waitStatic(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return condition()
    }

    // MARK: the helper

    /// `helper run <lab session> ...`: the only way a Herdr call that is not the client is made. The calling pane's own HERDR_ variables are removed.
    @discardableResult
    func helperRun(_ args: [String]) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: helper)
        p.arguments = ["run", session] + args
        var env = ProcessInfo.processInfo.environment
        for k in ["HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_ENV", "HERDR_SOCKET_PATH"] { env.removeValue(forKey: k) }
        p.environment = env
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func uptime() -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/uptime")
        let pipe = Pipe(); p.standardOutput = pipe
        try? p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let text = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.components(separatedBy: "load averages:").last?.trimmingCharacters(in: .whitespaces) ?? text
    }

    /// CPU seconds of a process, from `ps` (nil when it is gone).
    func cpuSeconds(pid: Int32) -> Double? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", "cputime=", "-p", "\(pid)"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        try? p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let t = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        // [[hh:]mm:]ss.ss
        let parts = t.split(separator: ":").map { Double($0) ?? 0 }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// The lab session's own server process: the one `herdr` whose command line has the lab name and the word server (every other process with the name is a stand-in, a client or the helper).
    func serverPID() -> Int32? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "pid=,command="]
        let pipe = Pipe(); p.standardOutput = pipe
        try? p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        for line in String(decoding: d, as: UTF8.self).split(separator: "\n") {
            let l = String(line)
            guard l.contains(session), l.contains("herdr"), l.contains("server"), !l.contains("fm-herdr-lab"), !l.contains("lab-screen"), !l.contains("attach") else { continue }
            if let pid = Int32(l.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") { return pid }
        }
        return nil
    }

    // MARK: stand-in logs

    struct SizeLine { var time: Double; var cols: Int; var rows: Int }

    func sizeLines(_ label: String) -> [SizeLine] {
        guard let text = try? String(contentsOfFile: "\(logs)/\(label).log", encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let p = line.split(separator: " ")
            guard p.count == 4, p[1] == "size", let t = Double(p[0]), let c = Int(p[2]), let r = Int(p[3]) else { return nil }
            return SizeLine(time: t, cols: c, rows: r)
        }
    }

    func byteLines(_ label: String, since: Double) -> [String] {
        guard let text = try? String(contentsOfFile: "\(logs)/\(label).log", encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let p = line.split(separator: " ")
            guard p.count == 3, p[1] == "bytes", let t = Double(p[0]), t >= since else { return nil }
            return String(p[2])
        }
    }

    /// Every stand-in's last size line, and how many size lines the fleet has written in all.
    func fleetSizes() -> (last: [String: SizeLine], total: Int) {
        var last: [String: SizeLine] = [:]; var total = 0
        for l in BakeoffLab.fleetLabels { let s = sizeLines(l); total += s.count; if let x = s.last { last[l] = x } }
        return (last, total)
    }

    // MARK: clients

    func config(hideSingleTab: Bool = false, name: String = "client") throws -> URL {
        let dir = scratch.appendingPathComponent(name)
        let home = dir.appendingPathComponent("home").path, temp = dir.appendingPathComponent("tmp").path
        try FileManager.default.createDirectory(atPath: temp, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: temp).appendingPathComponent("source.toml")
        try "onboarding = false\n\n[keys]\nprefix = \"ctrl+a\"\n\n[ui]\nsidebar_start_collapsed = false\nhide_tab_bar_when_single_tab = \(hideSingleTab)\n"
            .write(to: source, atomically: true, encoding: .utf8)
        return try #require(try HerdrClientConfig.resolve(hideSidebar: true, custom: nil, home: home, temporaryDirectory: temp, sourceConfig: source))
    }

    func screen(_ c: FallbackTerminalController) -> String {
        c.view.visibleRowsText(0..<c.view.terminalDimensions.rows).joined(separator: "\n")
    }

    func wait(_ seconds: Double, every: Double = 0.1, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
        }
        return condition()
    }

    /// Size the client's view to exactly `cols` by `rows` cells, the way the app's host will: SwiftTerm's own cell size, then a check of the grid it reports.
    func setGrid(_ c: FallbackTerminalController, cols: Int, rows: Int) {
        let v = c.view
        let d0 = v.terminalDimensions
        let opt = v.getOptimalFrameSize()
        let cw = opt.width / CGFloat(max(d0.cols, 1)), ch = opt.height / CGFloat(max(d0.rows, 1))
        var size = NSSize(width: CGFloat(cols) * cw + 0.5, height: CGFloat(rows) * ch + 0.5)
        for _ in 0..<4 {
            v.setFrameSize(size)
            let d = v.terminalDimensions
            if d.cols == cols && d.rows == rows { return }
            size.width += CGFloat(cols - d.cols) * cw
            size.height += CGFloat(rows - d.rows) * ch
        }
    }

    /// A new client opens on whatever the session's focus pointer shows, so each check puts the pointer on a known tab first (a focus call through the helper, the lab's own setup,
    /// not the thing being measured) and waits until the session reads it.
    func resetPointer(to label: String = "W01-T1") throws {
        let target = try tab(label)
        if (try? reader.snapshot())?.focusedTabID == target.id { return }
        helperRun(["tab", "focus", target.id])
        let end = Date().addingTimeInterval(10)
        while Date() < end { if (try? reader.snapshot())?.focusedTabID == target.id { return }; Thread.sleep(forTimeInterval: 0.1) }
    }

    /// A client at `cols` by `rows`, started with the generated config, tracked so `stopAll` ends it. It opens on `startAt` (default the first Claude-like stand-in).
    func attach(cols: Int, rows: Int, hideSingleTab: Bool = false, name: String = "client", startAt: String? = "W01-T1") throws -> FallbackTerminalController {
        if let startAt { try resetPointer(to: startAt) }
        let c = FallbackTerminalController()
        c.view.frame = NSRect(x: 0, y: 0, width: 1100, height: 640)
        setGrid(c, cols: cols, rows: rows)
        c.start(endpoint: endpoint, theme: .dark, clientConfig: try config(hideSingleTab: hideSingleTab, name: name))
        clients.append(c)
        return c
    }

    /// A client held by the app's own host (`ClientScreenHost`) in a window that is never shown: the host sizes the client to the area, as the lens does in Conn's window.
    func attachHosted(width: CGFloat, height: CGFloat, name: String = "hosted", startAt: String? = "W01-T1") throws -> (c: FallbackTerminalController, host: ClientScreenHost, window: NSWindow) {
        if let startAt { try resetPointer(to: startAt) }
        let c = FallbackTerminalController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = c.host
        c.host.setFrameSize(NSSize(width: width, height: height))
        c.start(endpoint: endpoint, theme: .dark, clientConfig: try config(name: name))
        clients.append(c)
        return (c, c.host, window)
    }

    func stopAll() async {
        for c in clients { c.stop() }
        _ = await wait(15) { clients.allSatisfy { !$0.running } }
        clients.removeAll()
    }

    /// The first tab of a workspace, by the workspace's label (SB, SPLIT, PROBE).
    func firstTab(ofWorkspace label: String) throws -> HerdrTab {
        let snap = try reader.snapshot()
        let ws = try #require(snap.workspaces.first { $0.label == label }, "no workspace \(label) in the lab session")
        return try #require(snap.tabs(in: ws.id).first, "workspace \(label) has no tab")
    }

    /// The window sizes of the fleet as `cols x rows: count`, most common first.
    func fleetDistribution() -> String {
        var counts: [String: Int] = [:]
        for (_, s) in fleetSizes().last { counts["\(s.cols)x\(s.rows)", default: 0] += 1 }
        return counts.sorted { $0.value > $1.value }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
    }

    /// Wait until every stand-in of the fleet reports `cols` columns and no new size line has come for `quiet` seconds. Returns the seconds the wait took, or nil.
    func fleetSettles(onColumns cols: Int, quiet: Double = 1.5, within seconds: Double = 40) async -> Double? {
        let t0 = Date()
        var lastTotal = -1, stableSince = Date()
        while Date().timeIntervalSince(t0) < seconds {
            let f = fleetSizes()
            if f.total != lastTotal { lastTotal = f.total; stableSince = Date() }
            if f.last.count == 30, f.last.values.allSatisfy({ $0.cols == cols }), Date().timeIntervalSince(stableSince) >= quiet { return Date().timeIntervalSince(t0) }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return nil
    }

    /// The tab of a stand-in, by its label (W03-T2).
    func tab(_ label: String) throws -> HerdrTab {
        try #require(try reader.snapshot().tabs.first { $0.label == label }, "no tab \(label) in the lab session")
    }

    func keymap(for config: URL) throws -> HerdrClientKeymap { try HerdrClientKeymap.load(configPath: config) }

    /// Move the client to a tab by typed keys, as a sidebar click does; how long the focus pointer took to read the target.
    func typedMove(_ c: FallbackTerminalController, to tab: HerdrTab, keymap: HerdrClientKeymap) async throws -> (landed: Bool, seconds: Double, reason: String) {
        let snap = try reader.snapshot()
        let stages = try HerdrClientNavigation.plan(to: .tab(tab.id), in: snap, keymap: keymap)
        let reader = self.reader
        let navigator = HerdrClientNavigator(send: { bytes in await MainActor.run { _ = c.sendNavigation(bytes) } },
                                             readFocus: { await Task.detached { (try? reader.snapshot()).map { HerdrClientNavigator.Focus(workspaceID: $0.focusedWorkspaceID, tabID: $0.focusedTabID) } }.value })
        let t0 = Date()
        let outcome = await navigator.run(stages)
        let dt = Date().timeIntervalSince(t0)
        if case .failed(_, _, let why) = outcome { return (false, dt, why) }
        return (true, dt, "")
    }

    /// Seconds until the focus pointer reads `tabID` (nil within the limit: never).
    func pointerReaches(tab tabID: String, within seconds: Double, from t0: Date) async -> Double? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if (try? reader.snapshot())?.focusedTabID == tabID { return Date().timeIntervalSince(t0) }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return nil
    }

    /// Seconds until the client's screen shows the stand-in's marker (`W03-T2 tick`).
    func screenShows(_ c: FallbackTerminalController, label: String, within seconds: Double, from t0: Date) async -> Double? {
        let marker = "\(label) tick"
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if screen(c).contains(marker) { return Date().timeIntervalSince(t0) }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return nil
    }

    /// How many times the focus pointer (workspace, tab) changed over the next `seconds`: the loop check.
    func pointerChanges(over seconds: Double) async -> Int {
        var last = (try? reader.snapshot()).map { "\($0.focusedWorkspaceID ?? "-")/\($0.focusedTabID ?? "-")" }
        var n = 0
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let now = (try? reader.snapshot()).map { "\($0.focusedWorkspaceID ?? "-")/\($0.focusedTabID ?? "-")" }
            if now != last { n += 1; last = now }
        }
        return n
    }

    func dump(_ name: String, _ text: String) {
        let dir = URL(fileURLWithPath: logs).deletingLastPathComponent().appendingPathComponent("screens")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? text.write(to: dir.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }
}

/// Runs one check with a rig and stops every client it started, whether the check threw or not (the helper's teardown follows the whole suite).
@MainActor func withRig(_ body: @MainActor (BakeoffRig) async throws -> Void) async throws {
    let rig = try BakeoffRig()
    do { try await body(rig) } catch { await rig.stopAll(); throw error }
    await rig.stopAll()
}

func median(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.sorted()[xs.count / 2] }
func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let s = xs.sorted(); return s[min(s.count - 1, Int((Double(s.count) * p).rounded(.up)) - 1 < 0 ? 0 : Int((Double(s.count) * p).rounded(.up)) - 1)]
}
func ms(_ x: Double) -> String { String(format: "%.0f ms", x * 1000) }

extension SwiftTermMainActorTests {
@Suite("Herdr client bake-off, lab end to end", .enabled(if: BakeoffLab.requested), .serialized) @MainActor struct HerdrClientBakeoffLabTests {

    // MARK: check 1: the client draws a Claude Code and a Codex pane at the Conn pane size, with the tab row hidden

    @Test(.enabled(if: BakeoffLab.runA)) func check1TheClientDrawsAtThePaneSize() async throws {
        try await withRig { rig in
        let cols = 150, rows = 40
        // The two config arms: the tab row as Herdr draws it, and with Herdr's single-tab hiding on. Workspace W01 has three tabs, SB has one.
        for hide in [false, true] {
            let c = try rig.attach(cols: cols, rows: rows, hideSingleTab: hide, name: "c1-\(hide)")
            let dims = c.view.terminalDimensions
            #expect(await rig.wait(15) { rig.screen(c).contains("W01-T1 tick") }, "the client did not draw W01-T1:\n\(rig.screen(c))")
            // The pane is 119 columns until the client's size reaches it, so the border is read once it spans the client's width.
            _ = await rig.wait(20) { (rig.screen(c).split(separator: "\n").first { $0.contains("╭") && $0.contains("╮") }.map { $0.trimmingCharacters(in: .whitespaces).count } ?? 0) >= cols - 2 }
            let km = try rig.keymap(for: try rig.config(hideSingleTab: hide, name: "c1-km-\(hide)"))
            let claude = rig.screen(c)
            rig.dump("c1-claude-hide\(hide)", claude)
            // The Claude-like stand-in: the top border of its box is one unbroken line, as wide as the pane.
            let top = claude.split(separator: "\n").first { $0.contains("╭") && $0.contains("╮") }.map(String.init) ?? ""
            let width = top.trimmingCharacters(in: .whitespaces).count
            rig.say("check 1: tab-row hiding \(hide ? "on" : "off"): client \(dims.cols)x\(dims.rows); Claude-like box top border \(width) columns wide, unbroken=\(top.contains("╭") && top.contains("╮")); first row \"\(claude.split(separator: "\n", omittingEmptySubsequences: false).first.map { String($0.prefix(60)) } ?? "")\"")
            // The Codex-like stand-in, one tab on.
            let t2 = try rig.tab("W01-T2")
            let move = try await rig.typedMove(c, to: t2, keymap: km)
            #expect(move.landed, "could not move to W01-T2: \(move.reason)")
            #expect(await rig.wait(10) { rig.screen(c).contains("W01-T2 tick") }, "the Codex-like stand-in did not draw:\n\(rig.screen(c))")
            let codex = rig.screen(c); rig.dump("c1-codex-hide\(hide)", codex)
            let bar = codex.split(separator: "\n").first { $0.contains("━") }.map(String.init) ?? ""
            rig.say("check 1: tab-row hiding \(hide ? "on" : "off"): Codex-like rule line \(bar.trimmingCharacters(in: .whitespaces).count) columns wide")
            // A single-tab workspace: is a tab row drawn above it?
            let sb = try rig.firstTab(ofWorkspace: "SB")
            _ = try await rig.typedMove(c, to: sb, keymap: km)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let single = rig.screen(c); rig.dump("c1-singletab-hide\(hide)", single)
            let firstRow = single.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            rig.say("check 1: tab-row hiding \(hide ? "on" : "off"): single-tab workspace, first row \"\(firstRow.prefix(70))\" (a tab row shows a tab number and a +)")
            c.stop()
            _ = await rig.wait(10) { !c.running }
        }
        }
    }

    // MARK: check 2: the fleet's size follows the pane area; debounce, Fit fleet to window, repaint cost across 30 agents

    @Test(.enabled(if: BakeoffLab.runA)) func check2TheFleetFollowsThePaneArea() async throws {
        try await withRig { rig in
            let c = try rig.attach(cols: 150, rows: 40, name: "c2")
            #expect(await rig.wait(20) { rig.screen(c).contains("tick") }, "the client did not draw:\n\(rig.screen(c))")
            let base = await rig.fleetSettles(onColumns: 149)
            #expect(base != nil, "the fleet did not settle at 149 columns: \(rig.fleetDistribution())")
            rig.say("check 2: client 150x40 puts all 30 agents at \(rig.fleetDistribution())")
            let server = rig.serverPID(), client = c.view.process.shellPid
            rig.say("check 2: server pid found=\(server != nil)")
            // A drag: 150 to 90 columns in steps of 3, then back up to 120, one step every 50 ms (30 steps), rows fixed. The debounce arms hold the grid until the drag has been quiet for the delay.
            let path = Array(stride(from: 147, through: 90, by: -3)) + Array(stride(from: 93, through: 120, by: 3))
            for (name, delay) in [("follow every step", Double?.none), ("debounce 250 ms", 0.25), ("debounce 400 ms", 0.4)] {
                rig.setGrid(c, cols: 150, rows: 40)
                _ = await rig.fleetSettles(onColumns: 149)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let linesBefore = rig.fleetSizes().total, resizesBefore = c.resizes
                let serverCPU0 = server.flatMap { rig.cpuSeconds(pid: $0) }, clientCPU0 = rig.cpuSeconds(pid: client)
                let load0 = rig.uptime()
                let t0 = Date()
                for w in path {
                    if delay == nil { rig.setGrid(c, cols: w, rows: 40) }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                let dragEnd = Date()
                if let d = delay { try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000)); rig.setGrid(c, cols: 120, rows: 40) }
                let settled = await rig.fleetSettles(onColumns: 119)
                let lastChange = rig.fleetSizes().last.values.map(\.time).max() ?? 0
                let toFinal = lastChange - dragEnd.timeIntervalSince1970
                let serverCPU1 = server.flatMap { rig.cpuSeconds(pid: $0) }, clientCPU1 = rig.cpuSeconds(pid: client)
                let load1 = rig.uptime()
                rig.say("check 2: \(name): client resizes \(c.resizes - resizesBefore), window-size changes seen by the 30 agents \(rig.fleetSizes().total - linesBefore), last agent at the final size \(String(format: "%.2f", max(toFinal, 0))) s after the drag ended (settled=\(settled != nil)), server CPU \(serverCPU0.flatMap { a in serverCPU1.map { String(format: "%.2f s", $0 - a) } } ?? "n/a"), client CPU \(clientCPU0.flatMap { a in clientCPU1.map { String(format: "%.2f s", $0 - a) } } ?? "n/a"), drag took \(String(format: "%.1f", dragEnd.timeIntervalSince(t0))) s, load \(load0) -> \(load1)")
            }
            // Fit fleet to window: what does a second client do to the fleet's size, and what brings it back to the first client's?
            rig.setGrid(c, cols: 150, rows: 40)
            _ = await rig.fleetSettles(onColumns: 149)
            let b = try rig.attach(cols: 100, rows: 30, name: "c2b")
            #expect(await rig.wait(15) { rig.screen(b).contains("tick") }, "the second client did not draw:\n\(rig.screen(b))")
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            rig.say("check 2: a second, smaller client attached at 100x30: the fleet is \(rig.fleetDistribution())")
            rig.setGrid(b, cols: 170, rows: 45); try? await Task.sleep(nanoseconds: 4_000_000_000)
            rig.say("check 2: the second client grows to 170x45: the fleet is \(rig.fleetDistribution())")
            rig.setGrid(c, cols: 150, rows: 40)             // the same size again: no size change reaches the client
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            rig.say("check 2: the first client sets its own size again (unchanged): the fleet is \(rig.fleetDistribution())")
            rig.setGrid(c, cols: 151, rows: 40); try? await Task.sleep(nanoseconds: 2_000_000_000)
            rig.say("check 2: the first client nudges to 151: the fleet is \(rig.fleetDistribution())")
            rig.setGrid(c, cols: 150, rows: 40); try? await Task.sleep(nanoseconds: 3_000_000_000)
            rig.say("check 2: and back to 150: the fleet is \(rig.fleetDistribution())")
            b.stop(); _ = await rig.wait(10) { !b.running }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            rig.say("check 2: the second client stopped: the fleet is \(rig.fleetDistribution())")
        }
    }

    // MARK: check 3: scrollback is not hard-wrapped narrow after a drag

    @Test(.enabled(if: BakeoffLab.runA)) func check3ScrollbackIsNotHardWrappedAfterADrag() async throws {
        try await withRig { rig in
            let c = try rig.attach(cols: 150, rows: 40, name: "c3")
            #expect(await rig.wait(20) { rig.screen(c).contains("tick") })
            let km = try rig.keymap(for: try rig.config(name: "c3-km"))
            let sb = try rig.firstTab(ofWorkspace: "SB")
            let move = try await rig.typedMove(c, to: sb, keymap: km)
            #expect(move.landed, "could not move to SB: \(move.reason)")
            let pane = try #require(rig.panes["SB"])
            // 200 numbered lines of 140 characters, printed by a stand-in started in the SB shell pane while the pane is 149 columns wide.
            rig.helperRun(["pane", "run", pane, "python3 -I '\(BakeoffLab.tools)/lab-screen.py' --session '\(rig.session)' --label SB --mode fleet --scrollback 200 --scrollback-width 140 --log '\(rig.logs)/SB.log'"])
            @MainActor func read(_ source: String) -> (distinct: Int, whole: Int, continuation: Int) {
                let out = rig.helperRun(["pane", "read", pane, "--source", source, "--lines", "800"]).out
                var numbers = Set<String>(), whole = 0, cont = 0
                for line in out.split(separator: "\n", omittingEmptySubsequences: true) {
                    let l = line.trimmingCharacters(in: .whitespaces)
                    if l.hasPrefix("SB0"), let n = l.split(separator: " ").first { numbers.insert(String(n)); if l.count >= 139 { whole += 1 } }
                    else if l.count > 3, l.allSatisfy({ $0 == "x" }) { cont += 1 }
                }
                return (numbers.count, whole, cont)
            }
            #expect(await rig.wait(30, every: 0.5) { read("recent").distinct >= 150 }, "the scrollback stand-in did not print its lines (the `recent` source holds everything but the last screenful)")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let wide = read("recent")
            rig.setGrid(c, cols: 90, rows: 40); try? await Task.sleep(nanoseconds: 3_000_000_000)
            let narrow = read("recent"), narrowU = read("recent-unwrapped")
            rig.setGrid(c, cols: 150, rows: 40); try? await Task.sleep(nanoseconds: 3_000_000_000)
            let back = read("recent"), backU = read("recent-unwrapped")
            rig.say("check 3: scrollback (the `recent` source: all but the last screenful) of 200 lines of 140 characters. At 150 columns: \(wide.distinct) lines seen, \(wide.whole) whole, \(wide.continuation) wrapped continuation rows. Narrowed to 90: \(narrow.distinct) seen, \(narrow.whole) whole, \(narrow.continuation) continuation rows (unwrapped source: \(narrowU.whole) whole, \(narrowU.continuation) continuation). Back at 150: \(back.distinct) seen, \(back.whole) whole, \(back.continuation) continuation rows (unwrapped source: \(backU.whole) whole, \(backU.continuation) continuation)")
            // What the client itself shows after the drag back.
            rig.dump("c3-after-drag", rig.screen(c))
        }
    }

    // MARK: check 4: the sidebar moves the client (typed keys or focus calls), and a click inside the screen moves the pointer

    @Test(.enabled(if: BakeoffLab.runA)) func check4TheSidebarMovesTheClient() async throws {
        try await withRig { rig in
            let c = try rig.attach(cols: 150, rows: 40, name: "c4")
            #expect(await rig.wait(20) { rig.screen(c).contains("tick") })
            let km = try rig.keymap(for: try rig.config(name: "c4-km"))
            let snap0 = try rig.reader.snapshot()
            let labels = BakeoffLab.fleetLabels
            let order = (0..<30).map { labels[($0 * 7 + 3) % 30] }
            let tabs: [String: HerdrTab] = Dictionary(uniqueKeysWithValues: snap0.tabs.compactMap { t in labels.contains(t.label) ? (t.label, t) : nil })
            #expect(tabs.count == 30, "expected 30 fleet tabs, saw \(tabs.count)")
            rig.say("check 4: \(snap0.workspaces.count) workspaces, \(snap0.tabs.count) tabs; load \(rig.uptime())")

            // Typed keys: the same path as a sidebar click in the app (plan, type, confirm by the focus pointer).
            var typedPointer: [Double] = [], typedScreen: [Double] = [], typedMisses = 0, typedLoops = 0
            for label in order {
                guard let tab = tabs[label] else { continue }
                let t0 = Date()
                let move = try await rig.typedMove(c, to: tab, keymap: km)
                if move.landed { typedPointer.append(move.seconds) } else { typedMisses += 1; rig.say("check 4: typed keys missed \(label): \(move.reason)") }
                if let s = await rig.screenShows(c, label: label, within: 8, from: t0) { typedScreen.append(s) } else { typedMisses += 1 }
                if await rig.pointerChanges(over: 1.2) > 0 { typedLoops += 1 }
            }
            rig.say("check 4: typed keys, 30 moves over 30 agents: pointer read the target on \(typedPointer.count), median \(ms(median(typedPointer))), 95th percentile \(ms(percentile(typedPointer, 0.95))); the client's screen showed the target on \(typedScreen.count), median \(ms(median(typedScreen))), 95th percentile \(ms(percentile(typedScreen, 0.95))); misses \(typedMisses); trials with a further pointer change \(typedLoops)")

            // Focus calls through the helper: `agent focus <pane>` and `tab focus <tab>` alternately. First the cost of a call that changes nothing (the helper and the CLI themselves).
            let here = try #require(try rig.reader.snapshot().focusedTabID)
            var overhead: [Double] = []
            for _ in 0..<3 { let t = Date(); rig.helperRun(["tab", "focus", here]); overhead.append(Date().timeIntervalSince(t)) }
            var focusPointer: [Double] = [], focusScreen: [Double] = [], focusMisses = 0, focusLoops = 0, callTimes: [Double] = []
            for (i, label) in order.enumerated() {
                guard let tab = tabs[label], let pane = rig.panes[label] else { continue }
                let t0 = Date()
                let call = i % 2 == 0 ? rig.helperRun(["agent", "focus", pane]) : rig.helperRun(["tab", "focus", tab.id])
                callTimes.append(Date().timeIntervalSince(t0))
                if call.status != 0 { focusMisses += 1; rig.say("check 4: focus call failed for \(label): \(call.out.prefix(120))"); continue }
                if let p = await rig.pointerReaches(tab: tab.id, within: 6, from: t0) { focusPointer.append(p) } else { focusMisses += 1 }
                if let s = await rig.screenShows(c, label: label, within: 8, from: t0) { focusScreen.append(s) } else { focusMisses += 1 }
                if await rig.pointerChanges(over: 1.2) > 0 { focusLoops += 1 }
            }
            rig.say("check 4: focus calls (helper + CLI, a no-op call costs \(ms(median(overhead)))), 30 moves: pointer read the target on \(focusPointer.count), median \(ms(median(focusPointer))), 95th percentile \(ms(percentile(focusPointer, 0.95))); the client's screen showed the target on \(focusScreen.count), median \(ms(median(focusScreen))), 95th percentile \(ms(percentile(focusScreen, 0.95))); misses \(focusMisses); trials with a further pointer change \(focusLoops)")

            // A client in copy mode: typed keys and focus calls.
            if let t1 = tabs["W02-T1"], let t2 = tabs["W06-T2"], let t3 = tabs["W09-T3"] {
                _ = try await rig.typedMove(c, to: t1, keymap: km)
                c.sendNavigation(km.prefix); try? await Task.sleep(nanoseconds: 150_000_000); c.sendNavigation(Array("[".utf8))
                let inCopy = await rig.wait(5) { rig.screen(c).contains("COPY") }
                rig.say("check 4: client in copy mode (status line seen: \(inCopy))")
                let typed = try await rig.typedMove(c, to: t2, keymap: km)
                try? await Task.sleep(nanoseconds: 500_000_000)
                rig.say("check 4: in copy mode, typed keys: landed=\(typed.landed) (\(typed.reason)); screen shows W06-T2=\(rig.screen(c).contains("W06-T2 tick")); still in copy mode=\(rig.screen(c).contains("COPY"))")
                rig.helperRun(["tab", "focus", t3.id])
                let p = await rig.pointerReaches(tab: t3.id, within: 5, from: Date())
                let shown = await rig.screenShows(c, label: "W09-T3", within: 5, from: Date())
                rig.say("check 4: in copy mode, focus call: pointer reached=\(p != nil), screen shows target=\(shown != nil), still in copy mode=\(rig.screen(c).contains("COPY"))")
                c.sendNavigation(Array("q".utf8)); try? await Task.sleep(nanoseconds: 500_000_000)
            }

            // A click inside the screen, as the lens delivers one when the keyboard is taken: SGR mouse reports typed into the client (the controller drops mouse reports while locked). First the tab row.
            c.takeKeyboard()
            if let w3 = tabs["W03-T1"], let w3c = tabs["W03-T3"] {
                _ = try await rig.typedMove(c, to: w3, keymap: km)
                try? await Task.sleep(nanoseconds: 800_000_000)
                let row0 = rig.screen(c).split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
                if let r = row0.range(of: "W03-T3") {
                    let col = row0.distance(from: row0.startIndex, to: r.lowerBound) + 3
                    let t0 = Date()
                    c.view.send(Array("\u{1b}[<0;\(col);1M".utf8)); c.view.send(Array("\u{1b}[<0;\(col);1m".utf8))
                    let p = await rig.pointerReaches(tab: w3c.id, within: 5, from: t0)
                    let loops = await rig.pointerChanges(over: 1.5)
                    rig.say("check 4: a click on a tab in the client's tab row: pointer read the target after \(p.map { ms($0) } ?? "never"); further pointer changes in the next 1.5 s: \(loops)")
                } else { rig.say("check 4: could not find W03-T3 in the tab row: \"\(row0.prefix(80))\"") }
            }
            // A click on the other pane of a split tab, then three wheel reports; whether either reached the stand-in (it asks for mouse reports).
            let splitTab = try rig.firstTab(ofWorkspace: "SPLIT")
            _ = try await rig.typedMove(c, to: splitTab, keymap: km)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let leftPane = try #require(rig.panes["SPLIT-L"]), rightPane = try #require(rig.panes["SPLIT-R"])
            let before = try rig.reader.snapshot().focusedPaneID
            let epoch0 = Date().timeIntervalSince1970
            let tClick = Date()
            c.view.send(Array("\u{1b}[<0;130;12M".utf8)); c.view.send(Array("\u{1b}[<0;130;12m".utf8))
            var paneMoved: Double?
            let end = Date().addingTimeInterval(5)
            while Date() < end { if (try? rig.reader.snapshot())?.focusedPaneID == rightPane { paneMoved = Date().timeIntervalSince(tClick); break }; try? await Task.sleep(nanoseconds: 40_000_000) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let clickBytes = rig.byteLines("SPLIT-R", since: epoch0).count
            let epoch1 = Date().timeIntervalSince1970
            for _ in 0..<3 { c.view.send(Array("\u{1b}[<64;130;12M".utf8)); try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let wheelBytes = rig.byteLines("SPLIT-R", since: epoch1).count + rig.byteLines("SPLIT-L", since: epoch1).count
            rig.say("check 4: a click on the right pane of a split tab (focused pane before: \(before ?? "none"), left=\(leftPane), right=\(rightPane)): the focused pane became the right one after \(paneMoved.map { ms($0) } ?? "never"); byte lines that reached the right stand-in from the click and what followed: \(clickBytes); from three wheel-up reports: \(wheelBytes) (the stand-ins ask for mouse reports)")
        }
    }

    // MARK: check 6: the phone layout never appears above the 64-column guard

    @Test(.enabled(if: BakeoffLab.runA)) func check6ThePhoneLayoutNeverAppearsAboveTheGuard() async throws {
        try await withRig { rig in
            for cols in [40, 60, 63, 64, 65, 80, 150] {
                let c = try rig.attach(cols: cols, rows: 40, name: "c6-\(cols)")
                let dims = c.view.terminalDimensions
                _ = await rig.wait(10) { rig.screen(c).contains("tick") || rig.screen(c).contains("switch") }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let text = rig.screen(c)
                rig.dump("c6-\(cols)", text)
                // The phone layout has a header with `tab <n>` and a `switch` button; the desktop layout's first row is the tab row (a tab number or name, then a +).
                let first = text.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let phone = text.contains(" switch") || text.range(of: "tab [0-9]+ *│", options: .regularExpression) != nil
                let desktop = !phone && first.contains("+")
                rig.say("check 6: client \(dims.cols)x\(dims.rows): phone layout=\(phone), desktop tab row seen=\(desktop), first row \"\(first.prefix(40))\", marker seen=\(text.contains("W01-T1 tick"))")
                c.stop(); _ = await rig.wait(10) { !c.running }
            }
        }
    }

    // MARK: check 7: Firstmate's foreground-client probe and cleanup while a client is attached

    @Test(.enabled(if: BakeoffLab.runA)) func check7FirstmatesForegroundProbe() async throws {
        try await withRig { rig in
            @MainActor func titleClear() -> String {
                let out = rig.helperRun(["terminal", "title", "clear"]).out
                if let data = out.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let result = obj["result"] as? [String: Any] {
                    let reason = (result["reason"] as? String) ?? ""
                    return reason.isEmpty ? String(describing: result["type"] ?? "?") : reason
                }
                return String(out.prefix(160)).replacingOccurrences(of: "\n", with: " ")
            }
            rig.say("check 7: no client attached: terminal title clear says \(titleClear())")
            let c = try rig.attach(cols: 150, rows: 40, name: "c7")
            #expect(await rig.wait(20) { rig.screen(c).contains("tick") })
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            rig.say("check 7: embedded client attached at 150x40: terminal title clear says \(titleClear())")
            // Closing a tab while the client is attached: what Herdr itself does (Firstmate's refusal is its own rule, read separately).
            let sbWS = try #require(try rig.reader.snapshot().workspaces.first { $0.label == "SB" })
            let created = rig.helperRun(["tab", "create", "--workspace", sbWS.id, "--label", "CLOSE-A", "--no-focus", "--cwd", NSTemporaryDirectory()])
            let closeA = (try? rig.reader.snapshot())?.tabs.first { $0.label == "CLOSE-A" }
            if let t = closeA { let r = rig.helperRun(["tab", "close", t.id]); rig.say("check 7: closing a tab that is not the viewed one, client attached: exit \(r.status) \(r.out.prefix(100).replacingOccurrences(of: "\n", with: " "))") }
            else { rig.say("check 7: could not create CLOSE-A: \(created.out.prefix(100))") }
            // Stop: how long until the probe answers no_foreground_client.
            let t0 = Date()
            c.stop()
            _ = await rig.wait(10) { !c.running }
            var seconds: Double?
            while Date().timeIntervalSince(t0) < 15 { if titleClear() == "no_foreground_client" { seconds = Date().timeIntervalSince(t0); break }; try? await Task.sleep(nanoseconds: 250_000_000) }
            rig.say("check 7: after Stop: no_foreground_client after \(seconds.map { String(format: "%.1f s", $0) } ?? "more than 15 s"); title clear now says \(titleClear())")
            // A client whose view has no size.
            let z = FallbackTerminalController()
            z.view.frame = .zero
            z.start(endpoint: rig.endpoint, theme: .dark, clientConfig: try rig.config(name: "c7z"))
            rig.clients.append(z)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            rig.say("check 7: client started with a zero-size view (\(z.view.terminalDimensions.cols)x\(z.view.terminalDimensions.rows), running=\(z.running)): terminal title clear says \(titleClear())")
            z.stop(); _ = await rig.wait(10) { !z.running }
            // Conn quitting without Stop: the controller is released. What Herdr's own answer says 15 s later is the evidence (a kill probe cannot tell a zombie from a live process, and
            // SwiftTerm's own deinit ends and reaps its child, so a client that stays means something still holds the controller). A leftover client is ended by pid, never pid 0 or 1.
            var dropped: FallbackTerminalController? = FallbackTerminalController()
            dropped!.view.frame = NSRect(x: 0, y: 0, width: 1100, height: 640)
            dropped!.start(endpoint: rig.endpoint, theme: .dark, clientConfig: try rig.config(name: "c7d"))
            let pid = dropped!.view.process.shellPid
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            let before = titleClear()
            dropped = nil
            var after = titleClear(), clearedAfter: Double?
            let t1 = Date()
            while Date().timeIntervalSince(t1) < 15 { after = titleClear(); if after == "no_foreground_client" { clearedAfter = Date().timeIntervalSince(t1); break }; try? await Task.sleep(nanoseconds: 500_000_000) }
            rig.say("check 7: controller released without Stop: before \(before); Herdr says no_foreground_client after \(clearedAfter.map { String(format: "%.1f s", $0) } ?? "more than 15 s (the client was still attached: answer \(after))")")
            if clearedAfter == nil, pid > 1 { kill(pid, SIGTERM) }
        }
    }

    // MARK: check 8: what the lens shows when its client ends by itself (a stand-in for the version change an update causes)

    @Test(.enabled(if: BakeoffLab.runA)) func check8AClientThatEndsOnItsOwn() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-lens-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bin = dir.appendingPathComponent("herdr").path
        try "#!/bin/sh\necho client running\nsleep 9\necho 'protocol_mismatch: server 0.9.6 client 0.9.5'\nexit 9\n".write(toFile: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin)
        let c = FallbackTerminalController()
        c.view.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        c.start(endpoint: HerdrEndpoint(session: "demo", socketDirectory: "/tmp/conn-no-sockets", binaryPath: bin), theme: .dark)
        defer { c.stop() }
        let ended = await BakeoffRig.waitStatic(40) { !c.running }
        print("lab: check 8: a client that ends by itself after \(Int(FallbackTerminalController.quickExitSeconds)) s: ended=\(ended), exit code \(c.exitCode.map(String.init) ?? "none"), failure text shown=\(c.failureText != nil) (the view then shows the Attach card with the exit code; Herdr's last words are not shown for a client that ran this long); a real `herdr update` is not run in a lab (it is server-wide)")
        fflush(stdout)
    }

    // MARK: run B: the N5 code against real Herdr

    /// Check 2, with the app's host: a window drag is one resize of the fleet.
    @Test(.enabled(if: BakeoffLab.runB)) func check2bTheHostMakesADragOneFleetResize() async throws {
        try await withRig { rig in
            let (c, host, _) = try rig.attachHosted(width: 1100, height: 640, name: "c2b-host")
            #expect(await rig.wait(20) { rig.screen(c).contains("tick") }, "the client did not draw:\n\(rig.screen(c))")
            let grid0 = c.grid
            let base = await rig.fleetSettles(onColumns: grid0.cols - 1)
            #expect(base != nil, "the fleet did not settle at the host's width: client \(grid0), fleet \(rig.fleetDistribution())")
            rig.say("check 2 (run B): a 1100 by 640 point area gives the client \(grid0.cols)x\(grid0.rows) and the fleet \(rig.fleetDistribution())")
            let server = rig.serverPID(), clientPid = c.view.process.shellPid
            // The same drag as run A (40 steps, 50 ms apart, 1100 to 700 points and back to 1100), through the host's own debounce.
            var widths: [CGFloat] = []
            for i in 1...20 { widths.append(CGFloat(1100 - i * 20)) }
            for i in 1...20 { widths.append(CGFloat(700 + i * 20)) }
            let commits0 = host.commits, resizes0 = c.resizes, lines0 = rig.fleetSizes().total
            let cpu0 = server.flatMap { rig.cpuSeconds(pid: $0) }, ccpu0 = rig.cpuSeconds(pid: clientPid), load0 = rig.uptime()
            let t0 = Date()
            for w in widths { host.setFrameSize(NSSize(width: w, height: 640)); try? await Task.sleep(nanoseconds: 50_000_000) }
            let dragEnd = Date()
            let settled = await rig.fleetSettles(onColumns: grid0.cols - 1)
            let toFinal = (rig.fleetSizes().last.values.map(\.time).max() ?? 0) - dragEnd.timeIntervalSince1970
            let cpu1 = server.flatMap { rig.cpuSeconds(pid: $0) }, ccpu1 = rig.cpuSeconds(pid: clientPid)
            // The client's resizes are counted on the main queue, so give the last one a moment.
            try? await Task.sleep(nanoseconds: 500_000_000)
            rig.say("check 2 (run B): host drag of 40 steps: commits \(host.commits - commits0), client resizes \(c.resizes - resizes0), window-size changes seen by the 30 agents \(rig.fleetSizes().total - lines0), last agent at the final size \(String(format: "%.2f", max(toFinal, 0))) s after the drag ended (settled=\(settled != nil)), server CPU \(cpu0.flatMap { a in cpu1.map { String(format: "%.2f s", $0 - a) } } ?? "n/a"), client CPU \(ccpu0.flatMap { a in ccpu1.map { String(format: "%.2f s", $0 - a) } } ?? "n/a"), drag took \(String(format: "%.1f", dragEnd.timeIntervalSince(t0))) s, load \(load0) -> \(rig.uptime())")
            // One commit when the drag goes quiet, plus one for each full `maxWait` the drag outlasts (a drag that never stops still moves the fleet now and then).
            let allowed = 1 + Int(dragEnd.timeIntervalSince(t0) / host.debounce.maxWait)
            #expect(host.commits - commits0 <= allowed, "the host committed \(host.commits - commits0) times during one drag of \(String(format: "%.1f", dragEnd.timeIntervalSince(t0))) s")
            // Fit Fleet to Window: a narrower area that the debounce has not applied yet is applied now.
            host.debounce.delay = 30; host.debounce.maxWait = 60
            host.setFrameSize(NSSize(width: 900, height: 640))
            let held = c.grid
            let t1 = Date()
            let fitted = host.fitNow()
            let reached = await rig.fleetSettles(onColumns: (fitted?.cols ?? 0) - 1)
            rig.say("check 2 (run B): Fit Fleet to Window with a held area: view \(held.cols)x\(held.rows) before, \(fitted.map { "\($0.cols)x\($0.rows)" } ?? "none") after; the fleet reached it in \(reached.map { String(format: "%.2f s", $0) } ?? "never") (\(String(format: "%.2f", Date().timeIntervalSince(t1))) s in all)")
            #expect(fitted != nil && reached != nil)
        }
    }

    /// Check 5: the lock in front of real Herdr. Events built in process go through the controller's filter and then to the window, as the app's monitor and AppKit do.
    @Test(.enabled(if: BakeoffLab.runB)) func check5TheLockDropsKeysAndMouseInFrontOfRealHerdr() async throws {
        try await withRig { rig in
            let (c, host, window) = try rig.attachHosted(width: 1100, height: 640, name: "c5")
            #expect(await rig.wait(20) { rig.screen(c).contains("W01-T1 tick") }, "the client did not draw:\n\(rig.screen(c))")
            _ = host
            let w3 = try rig.tab("W01-T3"), w1 = try rig.tab("W01-T1")
            let row0 = rig.screen(c).split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let r = try #require(row0.range(of: "W01-T3"), "the tab row has no W01-T3: \(row0)")
            let col = row0.distance(from: row0.startIndex, to: r.lowerBound) + 3
            let m = try #require(c.gridMetrics())
            // A cell of the client's screen as a point of the window (the host is flipped and the view sits at its top left; window coordinates grow upwards).
            func point(col: Int, row: Int) -> NSPoint { NSPoint(x: (CGFloat(col) - 0.5) * m.cellWidth, y: window.contentView!.frame.height - (CGFloat(row) - 0.5) * m.cellHeight) }
            func key(_ chars: String, _ code: UInt16, _ type: NSEvent.EventType = .keyDown, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
                try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                              characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
            }
            func mouse(_ type: NSEvent.EventType, _ p: NSPoint) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            // What the monitor and AppKit do with an event: the filter first, then, when it passes, the view. A mouse event goes to the view's own handler, because a window that is never
            // shown is not key and AppKit would spend the first click on making it key.
            @MainActor func deliver(_ e: NSEvent) -> Bool {
                guard let passed = c.filter(e) else { return false }
                switch passed.type {
                case .leftMouseDown: c.view.mouseDown(with: passed)
                case .leftMouseUp: c.view.mouseUp(with: passed)
                case .leftMouseDragged: c.view.mouseDragged(with: passed)
                default: window.sendEvent(passed)
                }
                return true
            }
            #expect(!c.lock.taken)
            window.makeFirstResponder(c.view)        // the view holds the keyboard, as after a Tab into it: the lock must still drop the keys
            // Locked: a key, Esc, a click on the W01-T3 tab and a drag reach neither the client's pty nor an agent, and the focus pointer stays.
            let since = Date().timeIntervalSince1970
            let lockedKeys = [try key("x", 7), try key("\u{1b}", 53), try key("\r", 36), try key("c", 8, .keyDown, [.control])]
            let lockedMouse = [try mouse(.leftMouseDown, point(col: col, row: 1)), try mouse(.leftMouseUp, point(col: col, row: 1)), try mouse(.leftMouseDragged, point(col: col + 5, row: 1))]
            var passedLocked = 0
            // The first key that meets a locked view holding the keyboard takes it away (a key then goes to the window, not the client), so each event gets the view holding the keyboard again.
            for e in lockedKeys + lockedMouse { window.makeFirstResponder(c.view); if deliver(e) { passedLocked += 1 } }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let stillOnT1 = (try? rig.reader.snapshot())?.focusedTabID == w1.id
            let leakedLocked = rig.byteLines("W01-T1", since: since).count
            rig.say("check 5 (run B): locked: \(lockedKeys.count) keys and \(lockedMouse.count) mouse events aimed at the client, \(passedLocked) passed the filter; bytes that reached the focused stand-in: \(leakedLocked); focus pointer stayed on W01-T1: \(stillOnT1)")
            #expect(passedLocked == 0 && leakedLocked == 0 && stillOnT1)
            // A Command chord passes the lock (the menu takes it) and is not a client key: nothing reaches the agent from it either.
            let chord = try key("l", 37, .keyDown, [.command])
            rig.say("check 5 (run B): locked: Cmd+L passes the filter: \(c.filter(chord) === chord)")
            #expect(c.filter(chord) === chord)
            // Conn's own typed navigation still moves a locked client (the sidebar's path).
            let km = try rig.keymap(for: try rig.config(name: "c5-km"))
            let move = try await rig.typedMove(c, to: try rig.tab("W01-T2"), keymap: km)
            rig.say("check 5 (run B): locked: the sidebar's typed move to W01-T2 landed=\(move.landed) in \(ms(move.seconds))")
            #expect(move.landed)
            _ = try await rig.typedMove(c, to: w1, keymap: km)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            // Taken: keys reach the focused agent through the client, Esc too, and a click on the W01-T3 tab moves the pointer.
            c.takeKeyboard()
            let since2 = Date().timeIntervalSince1970
            var passedTaken = 0
            for e in [try key("x", 7), try key("\u{1b}", 53)] where deliver(e) { passedTaken += 1 }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let bytes = rig.byteLines("W01-T1", since: since2)
            rig.say("check 5 (run B): taken: 2 keys (x, Esc) passed=\(passedTaken); bytes the focused stand-in received: \(bytes.joined(separator: " "))")
            #expect(passedTaken == 2 && bytes.contains { $0.contains("78") } && bytes.contains { $0.contains("1b") })
            let t0 = Date()
            _ = deliver(try mouse(.leftMouseDown, point(col: col, row: 1))); _ = deliver(try mouse(.leftMouseUp, point(col: col, row: 1)))
            let reached = await rig.pointerReaches(tab: w3.id, within: 6, from: t0)
            rig.say("check 5 (run B): taken: a click on the W01-T3 tab moved the focus pointer after \(reached.map { ms($0) } ?? "never")")
            #expect(reached != nil)
            // Giving the keyboard back locks again: the same key is dropped.
            c.giveKeyboardBack()
            window.makeFirstResponder(c.view)
            #expect(c.filter(try key("x", 7)) == nil)
            rig.say("check 5 (run B): after giving the keyboard back a key is dropped again: true")
        }
    }

    /// Check 6, with the host: the phone layout never appears, whatever the area does.
    @Test(.enabled(if: BakeoffLab.runB)) func check6bTheHostNeverLetsTheClientUnderTheGuard() async throws {
        try await withRig { rig in
            // A client that starts in a 300 point wide area (about 41 columns): the host gives it the smallest desktop grid, not 41 columns.
            let (c, host, _) = try rig.attachHosted(width: 300, height: 640, name: "c6b")
            _ = await rig.wait(20) { rig.screen(c).contains("tick") || rig.screen(c).contains("switch") }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            func layout(_ text: String) -> (phone: Bool, desktop: Bool) {
                let first = text.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let phone = text.contains(" switch") || text.range(of: "tab [0-9]+ *│", options: .regularExpression) != nil
                return (phone, !phone && first.contains("+"))
            }
            var text = rig.screen(c)
            rig.dump("c6b-narrow-start", text)
            var l = layout(text)
            rig.say("check 6 (run B): a client that starts in a 300 point area: grid \(c.grid.cols)x\(c.grid.rows), fit \(String(describing: host.fit)), phone layout=\(l.phone), desktop tab row=\(l.desktop)")
            #expect(c.grid.cols >= ClientFleetFit.minimumColumns && !l.phone)
            // A wide area, then a narrow one while the client runs: the grid is kept.
            host.setFrameSize(NSSize(width: 1000, height: 640))
            let wide = await rig.wait(10) { c.grid.cols > 100 }
            let kept = c.grid
            host.setFrameSize(NSSize(width: 300, height: 640))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            text = rig.screen(c); rig.dump("c6b-narrowed", text)
            l = layout(text)
            rig.say("check 6 (run B): wide (\(wide)), then 300 points while running: grid \(kept.cols)x\(kept.rows) -> \(c.grid.cols)x\(c.grid.rows), phone layout=\(l.phone), fit \(String(describing: host.fit))")
            #expect(c.grid == kept && !l.phone)
        }
    }
}
}
