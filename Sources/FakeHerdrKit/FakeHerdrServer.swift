// A stand-in Herdr: enough of the JSON API, the pane stream and `herdr status` for Conn to run against it.
//
// It exists because a real Herdr lab session needs a running default session (the lab helper's tripwire), which is not always
// there, and because anything that writes to a pane must never be tried on the live one. It speaks the same
// wire shapes Herdr 0.9.5 does for the calls Conn makes (checked against a read-only probe of a real session):
//   JSON API on <dir>/<session>/herdr.sock: ping, session.snapshot, events.subscribe, pane.read, pane.process_info, pane.send_input, pane.send_keys
//   (`pane.send_keys` takes `{pane_id, keys: [..]}` as Herdr 0.9.5's bundled API schema says; Herdr validates every key before it writes any, and so does this)
//   pane stream on <dir>/<session>/stream.sock, relayed by `FakeHerdr cli ... terminal session observe`
//   `FakeHerdr cli --session S status --json`
// Test-only control calls start with "fake.": set_state, add_pane, set_session, set_screen, set_protocol, mark, dump, stall, set_harness, set_key_behavior (also `devin`), set_snapshot_shape, set_focus,
// outage, return_panes, set_pid.
// Like real Herdr, each agent record carries `state_change_seq` (one counter for the whole session; a pane takes the next number when its state changes)
// and `completion_seq` (set when work completed: the pane went to `done`, or from `working` to `idle`; cleared when it works or is blocked again).
import Foundation
import ConnCore

public final class FakeHerdrServer: @unchecked Sendable {
    public struct Config {
        public var directory: String
        public var session: String
        public var agents = 32
        public var cols = 66
        public var rows = 59
        /// Lines a working pane prints per second.
        public var workingRate = 4.0
        public var workingFraction = 0.15
        public var frameInterval = 0.032
        public var serverProtocol = 22
        /// Lines of scrollback each pane starts with (what `pane.read` with source `recent` and format `text` returns above the screen).
        public var historyLines = 300
        /// Whether `fake.quit` may end the process. Only the stand-in's own executable sets it: a server inside a test or a check must never exit the process that hosts it.
        public var allowQuit = false
        public init(directory: String, session: String) { self.directory = directory; self.session = session }
    }

    final class Pane {
        let id: String, workspace: String, tab: String, label: String
        var state: AgentState
        var lines: [String]
        /// Lines that scrolled off the top of the screen, oldest first (real Herdr keeps these; its `ansi` read does not return them).
        var history: [String] = []
        var revision = 0
        var sent: [String] = []
        /// What the pane's `agent_session` says. `.numbered` is the stand-in's usual invented id (from the pane's place in the list);
        /// `.none` leaves the field out, as real Herdr does until an integration reports a session for the pane (`fake.add_pane`).
        enum Session { case numbered, none, value(String) }
        var session: Session = .numbered
        /// A screen set by `fake.set_screen` stays as it is (a real agent at a prompt prints nothing); the working ticker skips it.
        var frozen = false
        /// The harness name the snapshot gives the agent (`agent`): what picks its interrupt key in Conn.
        var harness = "claude"
        /// What a stop key does to this stand-in agent (`fake.set_key_behavior`): it interrupts after `keyDelay` seconds once `keyPresses` stop keys arrived within 1.5 s,
        /// or it ignores every key (an agent that does not stop).
        var ignoresKeys = false
        var keyDelay = 0.4
        var keyPresses = 1
        var stopKey = "esc"
        var stopTimes: [Date] = []
        /// `fake.set_key_behavior {devin: true}`: Devin's Escape rules as Firstmate verified them (`fm_control_interrupt_arm_signal`, `_press_gap`, `_hazard_signal`). One Escape on a working
        /// agent draws "esc again to interrupt" for 3 s (`armedUntil`) and stops nothing; a second inside that time stops it. On an idle agent two Escapes within 0.15 s open the
        /// revert picker (`revertPicker`, drawn as "Revert to step:" and a revert footer), one more Escape closes it, and an Enter while it is open reverts file changes (`reverted`).
        var devin = false
        var armedUntil: Date?
        var lastEsc: Date?
        var revertPicker = false
        var reverted = false
        /// A prompt drawn on the screen with `fake.set_screen` (Herdr's own state untouched, as a permission prompt it did not call blocked): an answer key clears it.
        var answersPrompt = false
        /// Herdr's counters for this pane (see the file header); nil until it has one.
        var stateSeq: Int?
        var completionSeq: Int?
        /// After `fake.outage`, a pane whose agent has not reported again: it stays in the session but is not in `agents` and reads `agent: null, unknown`,
        /// as the panes of a real Herdr do after a restart. `fake.return_panes` clears it.
        var detached = false
        /// The pid `pane.process_info` names as the pane's shell (`fake.set_pid`); nil answers null, as real Herdr does for a pane it has no shell for.
        var shellPID: Int?
        init(id: String, workspace: String, tab: String, label: String, state: AgentState, rows: Int) {
            self.id = id; self.workspace = workspace; self.tab = tab; self.label = label; self.state = state
            lines = Array(repeating: "", count: rows)
        }
    }

    public var config: Config
    private let lock = NSCondition()
    private var panes: [Pane] = []
    /// The pane the session's focus pointer is on (`fake.set_focus`); the first pane until one is set.
    private var focusedPaneID: String?
    private var subscribers: [UnixLineSocket] = []
    private var apiListener: UnixListener?
    private var streamListener: UnixListener?
    private var running = false
    private var serverProtocol: Int
    /// `fake.set_focus`; nil: the first workspace and tab.
    private var focus: (workspace: String, tab: String)?
    private var stalled = false
    /// `fake.set_snapshot_shape`: a snapshot without `panes`, the way a Herdr that renamed its fields would answer (a remote tunnel's "unknown reply").
    private var snapshotWithoutPanes = false
    /// `fake.set_snapshot_shape` with `reject`: `session.snapshot` answers an error object (a Herdr that does not know the method), while `ping` still answers.
    private var snapshotRejected = false
    private var tickCount = 0
    /// The session's counter for `state_change_seq`. Guarded by `lock`.
    private var sessionSeq = 0
    public private(set) var streamClients = 0

    public init(config: Config) {
        self.config = config
        self.serverProtocol = config.serverProtocol
        buildPanes()
    }

    private func buildPanes() {
        let n = config.agents
        for i in 0..<n {
            let ws = "w\(String(format: "%02d", i / 4 + 1))"
            let id = "\(ws):p\(i % 4 + 1)"
            let state: AgentState = i % 7 == 3 ? .blocked : (Double(i % 20) / 20.0 < config.workingFraction ? .working : (i % 5 == 0 ? .done : .idle))
            let p = Pane(id: id, workspace: ws, tab: "\(ws):t\(i % 4 + 1)", label: "agent \(i + 1)", state: state, rows: config.rows)
            Self.paint(p, cols: config.cols)
            sessionSeq += 1; p.stateSeq = sessionSeq
            if state == .done { p.completionSeq = sessionSeq }
            p.history = (0..<config.historyLines).map { "\u{1b}[2m#\($0 + 1)\u{1b}[0m earlier output of \(p.label): step \($0 + 1) of the change" }
            panes.append(p)
        }
    }

    static func paint(_ p: Pane, cols: Int) {
        p.lines[0] = "\u{1b}[38;2;217;119;87m ▐▛███▜▌\u{1b}[0m  \u{1b}[1mClaude Code\u{1b}[0m"
        p.lines[1] = "\u{1b}[38;2;217;119;87m▝▜█████▛▘\u{1b}[0m  \(p.label) · \(p.id)"
        p.lines[2] = "\u{1b}[2m" + String(repeating: "─", count: cols) + "\u{1b}[0m"
        p.revision += 1
    }

    // MARK: lifecycle

    public func start() throws {
        // The stand-in must never be placed in a real Herdr's socket directory.
        let real = (NSHomeDirectory() + "/.config/herdr") as NSString
        let target = (config.directory as NSString).standardizingPath
        if target == real.standardizingPath || target.hasPrefix(real.standardizingPath + "/") {
            throw NSError(domain: "FakeHerdr", code: 2, userInfo: [NSLocalizedDescriptionKey: "refusing to run inside \(real): that is where real Herdr sessions live"])
        }
        let dir = "\(config.directory)/\(config.session)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Say which reason it is: a live socket there, a path a Unix socket cannot hold, or something else.
        for name in ["herdr.sock", "stream.sock"] {
            let path = "\(dir)/\(name)"
            if path.utf8.count > 100 { throw NSError(domain: "FakeHerdr", code: 3, userInfo: [NSLocalizedDescriptionKey: "refusing: \(path) is too long for a Unix socket (limit about 100 bytes); use a shorter --dir"]) }
            if let probe = UnixLineSocket(path: path) { probe.close(); throw NSError(domain: "FakeHerdr", code: 4, userInfo: [NSLocalizedDescriptionKey: "refusing: something already answers at \(path); the stand-in never replaces a live socket"]) }
        }
        lock.lock(); running = true; lock.unlock()
        do { try listen(in: dir) } catch { lock.lock(); running = false; lock.unlock(); throw error }
        Thread.detachNewThread { [weak self] in self?.ticker() }
    }

    /// Open the two sockets and serve them. Used by `start` and again when an outage ends.
    private func listen(in dir: String) throws {
        guard let api = UnixListener(path: "\(dir)/herdr.sock"), let stream = UnixListener(path: "\(dir)/stream.sock") else {
            throw NSError(domain: "FakeHerdr", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot listen in \(dir): \(String(cString: strerror(errno)))"])
        }
        lock.lock(); apiListener = api; streamListener = stream; lock.unlock()
        Thread.detachNewThread { [weak self] in
            while let self = self, let c = api.accept() { Thread.detachNewThread { self.serveAPI(c) } }
        }
        Thread.detachNewThread { [weak self] in
            while let self = self, let c = stream.accept() { Thread.detachNewThread { self.serveStream(c) } }
        }
    }

    /// A Herdr restart as a client sees it: the sockets close for `seconds`, every subscriber is dropped, and when they open again the panes not in `keep` have
    /// lost their agents (they stay in the session, as a real restart leaves them). The pane streams already open are left running.
    private func outage(seconds: TimeInterval, keep: Set<String>) {
        lock.lock()
        let dir = "\(config.directory)/\(config.session)"
        let subs = subscribers; subscribers = []
        let (api, stream) = (apiListener, streamListener)
        lock.unlock()
        api?.close(); stream?.close()
        subs.forEach { $0.shutdown() }
        // The agents go with the server, after the sockets: nobody can read a snapshot in which they are already gone and the server still answers.
        lock.lock(); for p in panes where !keep.contains(p.id) { p.detached = true }; lock.unlock()
        Thread.sleep(forTimeInterval: seconds)
        guard isRunning else { return }
        try? listen(in: dir)
    }

    public func stop() {
        lock.lock(); running = false; let subs = subscribers; subscribers = []; let (api, stream) = (apiListener, streamListener); lock.unlock()
        lock.broadcast()
        api?.close(); stream?.close()
        subs.forEach { $0.shutdown() }
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Every change of a pane's state goes through here, with `lock` held: the session counter moves, the pane takes the new number, and the finish number
    /// follows Herdr's rule (set when work completed, cleared when the pane works or is blocked again). No change, no number.
    private func setState(_ p: Pane, _ new: AgentState) {
        let old = p.state
        guard old != new else { return }
        p.state = new
        sessionSeq += 1
        p.stateSeq = sessionSeq
        if new == .done || (old == .working && new == .idle) { p.completionSeq = sessionSeq }
        else if new == .working || new == .blocked { p.completionSeq = nil }
    }

    // MARK: simulated activity

    private func ticker() {
        var carry: [String: Double] = [:]
        let dt = 0.05
        while isRunning {
            Thread.sleep(forTimeInterval: dt)
            lock.lock()
            tickCount += 1
            for p in panes where p.state == .working && !p.frozen {
                carry[p.id, default: 0] += config.workingRate * dt
                while carry[p.id, default: 0] >= 1 {
                    carry[p.id]! -= 1
                    Self.appendLine(p, "\u{1b}[38;2;120;190;120m●\u{1b}[0m step \(p.revision) \u{1b}[2mreading files and thinking about the change\u{1b}[0m", cols: config.cols)
                }
            }
            lock.unlock()
            lock.broadcast()
        }
    }

    static func appendLine(_ p: Pane, _ text: String, cols: Int) {
        p.history.append(p.lines.removeFirst())
        if p.history.count > 5000 { p.history.removeFirst(p.history.count - 5000) }
        p.lines.append(text)
        p.revision += 1
    }

    private func broadcastEvent(_ name: String, _ data: [String: Any]) {
        lock.lock(); let subs = subscribers; lock.unlock()
        for s in subs { s.writeLine(["event": name, "data": data]) }
    }

    // MARK: JSON API

    private func snapshotJSON() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        var wsOrder: [String] = []
        for p in panes where !wsOrder.contains(p.workspace) { wsOrder.append(p.workspace) }
        let workspaces: [[String: Any]] = wsOrder.enumerated().map { i, w in
            let ps = panes.filter { $0.workspace == w }
            let st = ps.filter { !$0.detached }.map(\.state).min { $0.rollupRank < $1.rollupRank } ?? (ps.contains { $0.detached } ? .unknown : .idle)
            return ["workspace_id": w, "number": i + 1, "label": "space \(i + 1)", "focused": i == 0, "pane_count": ps.count, "tab_count": ps.count,
                    "active_tab_id": ps[0].tab, "agent_status": st.rawValue]
        }
        let tabs: [[String: Any]] = panes.enumerated().map { i, p in
            ["tab_id": p.tab, "workspace_id": p.workspace, "number": i % 4 + 1, "label": p.label, "pane_count": 1, "agent_status": (p.detached ? AgentState.unknown : p.state).rawValue, "focused": false]
        }
        let paneJSON: [[String: Any]] = panes.map { p in
            ["pane_id": p.id, "terminal_id": "term_\(p.id)", "workspace_id": p.workspace, "tab_id": p.tab, "focused": false, "cwd": "/tmp/fixture",
             "label": "", "agent": (p.detached ? NSNull() as Any : p.harness as Any), "agent_status": (p.detached ? AgentState.unknown : p.state).rawValue, "revision": p.revision]
        }
        let agents: [[String: Any]] = panes.filter { !$0.detached }.map { p in
            var a: [String: Any] = ["terminal_id": "term_\(p.id)", "agent": p.harness, "terminal_title_stripped": p.label, "agent_status": p.state.rawValue,
                                    "workspace_id": p.workspace, "tab_id": p.tab, "pane_id": p.id, "focused": false, "cwd": "/tmp/fixture"]
            if let n = p.stateSeq { a["state_change_seq"] = n }
            if let n = p.completionSeq { a["completion_seq"] = n }
            func session(_ value: String) -> [String: Any] { ["source": "fake", "agent": p.harness, "kind": "id", "value": value] }
            switch p.session {
            case .numbered: a["agent_session"] = session("00000000-0000-4000-8000-\(String(format: "%012d", panes.firstIndex { $0 === p } ?? 0))")
            case .value(let v): a["agent_session"] = session(v)
            case .none: break      // Herdr omits the field until an integration has reported a session
            }
            return a
        }
        let layouts: [[String: Any]] = panes.map { p in
            ["workspace_id": p.workspace, "tab_id": p.tab, "zoomed": false, "area": ["x": 0, "y": 0, "width": config.cols, "height": config.rows],
             "focused_pane_id": p.id, "panes": [["pane_id": p.id, "focused": true, "rect": ["x": 0, "y": 0, "width": config.cols, "height": config.rows]]], "splits": []]
        }
        let focusedPane = panes.first { $0.id == focusedPaneID }
        let focused = focusedPane ?? panes.first
        var snap: [String: Any] = ["version": "fake", "protocol": serverProtocol, "focused_workspace_id": focusedPane?.workspace ?? focus?.workspace ?? wsOrder.first ?? "",
                                   "focused_tab_id": focusedPane?.tab ?? focus?.tab ?? panes.first?.tab ?? "",
                                   "focused_pane_id": focused?.id ?? "", "workspaces": workspaces, "tabs": tabs, "panes": paneJSON, "layouts": layouts, "agents": agents]
        if snapshotWithoutPanes { snap.removeValue(forKey: "panes") }
        return ["result": ["type": "session_snapshot", "snapshot": snap]]
    }

    private func pane(_ id: String?) -> Pane? { lock.lock(); defer { lock.unlock() }; return panes.first { $0.id == id } }

    private func serveAPI(_ c: UnixLineSocket) {
        defer { c.close() }
        while let req = c.readJSON() {
            let id = req["id"] as? String ?? ""
            let method = req["method"] as? String ?? ""
            let params = req["params"] as? [String: Any] ?? [:]
            func reply(_ result: [String: Any]) { var r = result; r["id"] = id; c.writeLine(r) }
            func fail(_ code: String, _ msg: String) { c.writeLine(["id": id, "error": ["code": code, "message": msg]]) }
            lock.lock(); let isStalled = stalled; lock.unlock()
            if isStalled && method != "fake.stall" { continue }   // simulate a wedged server: requests get no answer
            switch method {
            case "ping":
                // Version, protocol and generation as Herdr's own `status` gives them, so a remote tunnel's status line can show them.
                lock.lock(); let sp = serverProtocol; lock.unlock()
                reply(["result": ["type": "pong", "version": "fake", "protocol": sp, "endpoint_protocol_generation": 1]])
            case "session.snapshot":
                lock.lock(); let rejected = snapshotRejected; lock.unlock()
                if rejected { fail("unknown_method", method) } else { reply(snapshotJSON()) }
            case "events.subscribe":
                lock.lock(); subscribers.append(c); lock.unlock()
                reply(["result": ["type": "subscription_started"]])
                // Keep the connection open: events are pushed by broadcastEvent. Block until the client goes away.
                while c.readLine() != nil {}
                lock.lock(); subscribers.removeAll { $0 === c }; lock.unlock()
                return
            case "pane.read":
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                // Shaped like real Herdr 0.9.5 (read-only probe of a live session): `visible` is the screen; `recent` with
                // format `text` is the scrollback above the screen plus the screen (`lines` keeps the newest N); `recent`
                // with format `ansi` is only the screen.
                let source = (params["source"] as? String) ?? "visible"
                let ansi = (params["format"] as? String) == "ansi"
                lock.lock()
                var rows = p.lines
                if source.hasPrefix("recent") && !ansi {
                    rows = p.history + p.lines
                    if let n = params["lines"] as? Int, n > 0 { rows = Array(rows.suffix(n)) }
                }
                if p.devin {
                    if let u = p.armedUntil, u > Date() { rows.append("esc again to interrupt") }
                    if p.revertPicker { rows += ["Revert to step:", "\u{21B5} revert"] }
                }
                let rev = p.revision
                lock.unlock()
                var text = rows.joined(separator: "\n")
                if !ansi { text = text.replacingOccurrences(of: "\u{1b}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression) }
                reply(["result": ["type": "pane_read", "read": ["pane_id": p.id, "source": source, "format": ansi ? "ansi" : "text", "text": text, "revision": rev, "truncated": false]]])
            case "pane.process_info":
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                lock.lock(); let shell = p.shellPID; lock.unlock()
                // Shaped like `PaneProcessInfo` in `herdr api schema --json`: the pane, its shell, the foreground group (none here) and the tty.
                reply(["result": ["type": "pane_process_info", "process_info": ["pane_id": p.id, "shell_pid": shell.map { $0 as Any } ?? NSNull(), "foreground_process_group_id": NSNull(), "foreground_processes": [Any](), "tty": NSNull()]]])
            case "pane.send_input":
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                let text = params["text"] as? String ?? ""
                let keys = params["keys"] as? [String] ?? []
                lock.lock()
                p.sent.append(text + (keys.isEmpty ? "" : " <" + keys.joined(separator: "+") + ">"))
                Self.appendLine(p, "\u{1b}[1m> \(text)\u{1b}[0m", cols: config.cols)
                if keys.contains("Enter") { setState(p, .working) }
                lock.unlock()
                lock.broadcast()
                broadcastEvent("pane.agent_status_changed", ["pane_id": p.id, "agent_status": p.state.rawValue])
                reply(["result": ["type": "ok"]])
                if keys.contains("Enter") {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self = self else { return }
                        self.lock.lock()
                        self.setState(p, .done)
                        Self.appendLine(p, "\u{1b}[38;2;120;190;120m●\u{1b}[0m done: \(text.prefix(40))", cols: self.config.cols)
                        self.lock.unlock()
                        self.lock.broadcast()
                        self.broadcastEvent("pane.agent_status_changed", ["pane_id": p.id, "agent_status": "done"])
                    }
                }
            case "pane.send_keys":
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                guard let names = params["keys"] as? [String], !names.isEmpty else { fail("invalid_params", "keys must be a non-empty list"); continue }
                // Herdr validates every key before it writes any byte: one bad name and nothing arrives.
                var keys: [String] = []
                for n in names {
                    guard let k = Self.normalizedKey(n) else { fail("invalid_key", "unknown key: \(n)"); keys = []; break }
                    keys.append(k)
                }
                if keys.isEmpty { continue }
                lock.lock()
                for k in keys { p.sent.append("<\(k)>") }
                lock.unlock()
                for k in keys { pressed(k, on: p) }
                lock.broadcast()
                reply(["result": ["type": "ok"]])
            // ---- test-only controls ----
            case "fake.set_harness":
                guard let p = pane(params["pane_id"] as? String), let a = params["agent"] as? String else { fail("bad_params", "pane_id, agent"); continue }
                lock.lock(); p.harness = a; lock.unlock()
                broadcastEvent("pane.updated", ["pane_id": p.id])
                reply(["result": ["type": "ok"]])
            case "fake.set_key_behavior":
                // How this agent takes a stop key: `ignores` (it never stops), or `interrupts` after `delay` seconds once `presses` stop keys (`stop_key`, esc or ctrl+c) arrive within 1.5 s.
                guard let p = pane(params["pane_id"] as? String) else { fail("bad_params", "pane_id"); continue }
                lock.lock()
                if let b = params["behavior"] as? String { p.ignoresKeys = b == "ignores" }
                if let d = params["delay"] as? Double { p.keyDelay = d }
                if let n = params["presses"] as? Int { p.keyPresses = max(1, n) }
                if let k = params["stop_key"] as? String { p.stopKey = Self.normalizedKey(k) ?? "esc" }
                if let b = params["prompt"] as? Bool { p.answersPrompt = b }
                if let b = params["devin"] as? Bool { p.devin = b; p.armedUntil = nil; p.lastEsc = nil; p.revertPicker = false; p.reverted = false }
                lock.unlock()
                reply(["result": ["type": "ok"]])
            case "fake.set_state":
                guard let p = pane(params["pane_id"] as? String), let s = params["state"] as? String else { fail("bad_params", "pane_id, state"); continue }
                lock.lock(); setState(p, AgentState(raw: s)); lock.unlock()
                broadcastEvent("pane.agent_status_changed", ["pane_id": p.id, "agent_status": s])
                reply(["result": ["type": "ok"]])
            case "fake.add_pane":
                // A new agent in its own space, as a freshly started worker looks to Herdr: `session` absent leaves `agent_session` out
                // (no integration has reported one yet); `fake.set_session` reports it later.
                guard let id = params["pane_id"] as? String, HerdrEndpoint.validPaneID(id), pane(id) == nil else { fail("bad_params", "pane_id (new, valid)"); continue }
                let ws = (params["workspace_id"] as? String) ?? id.split(separator: ":").first.map(String.init) ?? "wnew"
                let label = (params["label"] as? String) ?? "new agent"
                let p = Pane(id: id, workspace: ws, tab: "\(ws):t1", label: label, state: AgentState(raw: (params["state"] as? String) ?? "working"), rows: config.rows)
                if let a = params["agent"] as? String { p.harness = a }
                if let s = params["session"] as? String { p.session = .value(s) } else { p.session = .none }
                Self.paint(p, cols: config.cols)
                lock.lock()
                sessionSeq += 1; p.stateSeq = sessionSeq
                if p.state == .done { p.completionSeq = sessionSeq }
                panes.append(p); lock.unlock()
                broadcastEvent("pane.created", ["pane_id": id])
                reply(["result": ["type": "ok"]])
            case "fake.set_screen":
                // What the pane shows, from the top (the rest is blank): a test puts a permission prompt on a working pane. Herdr's own state is untouched.
                guard let p = pane(params["pane_id"] as? String), let rows = params["lines"] as? [String] else { fail("bad_params", "pane_id, lines"); continue }
                lock.lock()
                p.lines = Array((rows + Array(repeating: "", count: config.rows)).prefix(config.rows))
                p.revision += 1
                p.frozen = (params["freeze"] as? Bool) ?? true
                lock.unlock()
                lock.broadcast()
                reply(["result": ["type": "ok"]])
            case "fake.set_pid":
                // The shell pid `pane.process_info` answers for a pane (a test names a process it knows); absent or null makes it answer null.
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                lock.lock(); p.shellPID = params["pid"] as? Int; lock.unlock()
                reply(["result": ["type": "ok"]])
            case "fake.set_session":
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                lock.lock(); if let s = params["session"] as? String { p.session = .value(s) } else { p.session = .none }; lock.unlock()
                broadcastEvent("pane.updated", ["pane_id": p.id])
                reply(["result": ["type": "ok"]])
            case "fake.set_focus":
                // Where the session's one focus pointer is. A workspace and tab (the remote client's stand-in, `tools/fake-herdr-remote.py`) set `focus`;
                // a pane (another Herdr screen or a focus call) sets `focusedPaneID`.
                if let w = params["workspace_id"] as? String, let t = params["tab_id"] as? String {
                    lock.lock(); focus = (w, t); lock.unlock()
                    reply(["result": ["type": "ok"]])
                } else {
                    guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                    lock.lock(); focusedPaneID = p.id; lock.unlock()
                    broadcastEvent("pane.updated", ["pane_id": p.id])
                    reply(["result": ["type": "ok"]])
                }
            case "fake.set_protocol":
                lock.lock(); serverProtocol = (params["protocol"] as? Int) ?? 22; lock.unlock()
                reply(["result": ["type": "ok"]])
            case "fake.mark":
                // Append a line carrying the server's own monotonic clock, for end-to-end latency measurements.
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                lock.lock(); Self.appendLine(p, "MARK \(monotonicNanos())", cols: config.cols); lock.unlock()
                lock.broadcast()
                reply(["result": ["type": "ok"]])
            case "fake.dump":
                guard let p = pane(params["pane_id"] as? String) else { fail("pane_not_found", "no such pane"); continue }
                lock.lock(); let sent = p.sent, reverted = p.reverted, picker = p.revertPicker; lock.unlock()
                reply(["result": ["type": "dump", "sent": sent, "reverted": reverted, "revert_picker": picker]])
            case "fake.quit":
                // Ends the stand-in process (a machine of a fleet check going away); a check starts the executable again to bring it back.
                guard config.allowQuit else { fail("unknown_method", method); continue }
                reply(["result": ["type": "ok"]])
                stop()
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { exit(0) }
            case "fake.stall":
                lock.lock(); stalled = (params["on"] as? Bool) ?? true; lock.unlock()
                reply(["result": ["type": "ok"]])
            case "fake.set_snapshot_shape":
                lock.lock(); snapshotWithoutPanes = (params["without_panes"] as? Bool) ?? false; snapshotRejected = (params["reject"] as? Bool) ?? false; lock.unlock()
                reply(["result": ["type": "ok"]])
            case "fake.outage":
                // A Herdr restart: `seconds` with nothing listening (every subscriber is dropped), then the sockets come back and the agents of the panes that are
                // not in `keep` (a list of pane ids; none by default) do not: those panes stay in the session with `agent: null` until `fake.return_panes`.
                // Reply first: this very connection is one the outage closes.
                let seconds = max(0.2, (params["seconds"] as? Double) ?? (params["seconds"] as? Int).map(Double.init) ?? 3)
                let keep = Set((params["keep"] as? [String]) ?? [])
                reply(["result": ["type": "ok"]])
                // A thread of its own, like the server's others: it sleeps for the outage, and a shared queue's worker may not get a turn for minutes while a whole unit run keeps the pool busy.
                Thread.detachNewThread { [weak self] in self?.outage(seconds: seconds, keep: keep) }
            case "fake.return_panes":
                // The agents of these panes (all that are gone by default) report again: they are back in `agents` and Herdr says so (`pane.agent_detected`).
                let ids = (params["pane_ids"] as? [String]).map(Set.init)
                lock.lock()
                let back = panes.filter { $0.detached && (ids?.contains($0.id) ?? true) }
                for p in back { p.detached = false }
                lock.unlock()
                for p in back { broadcastEvent("pane.agent_detected", ["pane_id": p.id, "workspace_id": p.workspace]) }
                reply(["result": ["type": "ok", "returned": back.map(\.id)]])
            default: fail("unknown_method", method)
            }
        }
    }

    /// Herdr's logical key names (a subset of what `herdr pane send-keys` takes: the names are case-insensitive and `escape` is also accepted for `esc`),
    /// or nil for a name Herdr would refuse.
    static func normalizedKey(_ name: String) -> String? {
        let n = name.lowercased()
        switch n {
        case "escape", "esc": return "esc"
        case "enter", "tab", "space", "backspace", "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "delete": return n
        default:
            if n.count == 1, n.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x21 && $0.value < 0x7f }) { return n }
            if n.hasPrefix("ctrl+"), n.count == 6, let c = n.last, c.isLetter, c.isASCII { return n }
            return nil
        }
    }

    /// What a key does to the stand-in agent: a stop key interrupts a working one that takes it (after `keyDelay`), and a blocked one takes the answer keys
    /// (enter, 1, 2 and y move it on to working; esc, 3, n and ctrl+c cancel it to idle; up and down only move the selection).
    private func pressed(_ key: String, on p: Pane) {
        lock.lock()
        let now = Date()
        if p.devin {
            if key == "enter", p.revertPicker { p.reverted = true; p.revertPicker = false; lock.unlock(); return }
            if key == "esc" {
                if p.state == .working {
                    if let u = p.armedUntil, u > now { p.armedUntil = nil }             // armed: this press falls through to the interrupt below
                    else { p.armedUntil = now.addingTimeInterval(3); lock.unlock(); return }
                } else {
                    if p.revertPicker { p.revertPicker = false }
                    else if let l = p.lastEsc, now.timeIntervalSince(l) < 0.15 { p.revertPicker = true }
                    p.lastEsc = now
                    lock.unlock()
                    return
                }
            }
        }
        let answers = ["enter", "1", "2", "y"], cancels = ["esc", "3", "n", "ctrl+c"]
        if !p.ignoresKeys, answers.contains(key) || cancels.contains(key) {
            if p.state == .blocked || p.answersPrompt {
                let delay = p.keyDelay, becomes: AgentState = answers.contains(key) ? .working : .idle, onScreen = p.answersPrompt && p.state != .blocked
                p.answersPrompt = false
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self else { return }
                    self.lock.lock()
                    if onScreen {
                        // Herdr never said blocked: only the screen changes (and the state stays what it was).
                        p.lines = Array((["\u{1b}[2m[stand-in] prompt answered with \(key)\u{1b}[0m"] + Array(repeating: "", count: self.config.rows)).prefix(self.config.rows))
                        p.frozen = false; p.revision += 1
                        self.lock.unlock(); self.lock.broadcast()
                        return
                    }
                    guard p.state == .blocked else { self.lock.unlock(); return }
                    self.setState(p, becomes)
                    Self.appendLine(p, "\u{1b}[2m[stand-in] answered with \(key)\u{1b}[0m", cols: self.config.cols)
                    self.lock.unlock()
                    self.lock.broadcast()
                    self.broadcastEvent("pane.agent_status_changed", ["pane_id": p.id, "agent_status": becomes.rawValue])
                }
                return
            }
        }
        if p.state == .working, !p.ignoresKeys, key == p.stopKey {
            p.stopTimes = p.stopTimes.filter { now.timeIntervalSince($0) < 1.5 } + [now]
            if p.stopTimes.count >= p.keyPresses {
                p.stopTimes = []
                let delay = p.keyDelay
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self else { return }
                    self.lock.lock()
                    guard p.state == .working else { self.lock.unlock(); return }
                    self.setState(p, .idle)
                    Self.appendLine(p, "\u{1b}[2m[stand-in] Interrupted\u{1b}[0m", cols: self.config.cols)
                    self.lock.unlock()
                    self.lock.broadcast()
                    self.broadcastEvent("pane.agent_status_changed", ["pane_id": p.id, "agent_status": "idle"])
                }
                return
            }
        }
        lock.unlock()
    }

    // MARK: pane stream (what `herdr terminal session observe` relays)

    private func serveStream(_ c: UnixLineSocket) {
        defer { c.close() }
        guard let hello = c.readJSON(timeout: 5), let id = hello["pane"] as? String, let p = pane(id) else { return }
        lock.lock(); streamClients += 1; lock.unlock()
        defer { lock.lock(); streamClients -= 1; lock.unlock() }
        let cols = (hello["cols"] as? Int) ?? config.cols
        let rows = (hello["rows"] as? Int) ?? config.rows
        var sent: [String]? = nil
        var seq: UInt64 = 0
        var lastRevision = -1
        var lastSend = Date.distantPast
        while isRunning {
            lock.lock()
            // NSCondition is not re-entrant: read `running` directly while the lock is held.
            while running && p.revision == lastRevision && sent != nil { lock.wait(until: Date().addingTimeInterval(0.25)) }
            let rev = p.revision
            let lines = p.lines
            let stillRunning = running
            lock.unlock()
            if !stillRunning { return }
            let wait = config.frameInterval - Date().timeIntervalSince(lastSend)
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            lastSend = Date()
            lastRevision = rev
            // observer geometry: the pane keeps its own layout; crop or pad to what was asked for
            let visible = Array(lines.suffix(rows))
            var bytes = "\u{1b}[?2026h\u{1b}[?25l"
            let full = sent == nil
            if full { bytes += "\u{1b}[2J" }
            for (i, line) in visible.enumerated() where full || sent![i] != line {
                bytes += "\u{1b}[\(i + 1);1H\u{1b}[0m\u{1b}[2K\(line)"
            }
            bytes += "\u{1b}[?2026l"
            sent = visible
            seq += 1
            let frame = TerminalFrame(full: full, width: cols, height: rows, seq: seq, bytes: Array(bytes.utf8), sentAt: monotonicNanos())
            if !c.writeRawLine(FrameCodec.encode(frame)) { return }
        }
    }

    // MARK: status (the CLI side)

    public func statusJSON(clientProtocol: Int) -> Data {
        lock.lock(); let sp = serverProtocol; lock.unlock()
        let compatible = sp == clientProtocol
        let obj: [String: Any] = [
            "client": ["version": "fake", "channel": "stable", "protocol": clientProtocol, "endpoint_protocol_generation": 1, "session": config.session],
            "server": ["status": "running", "running": true, "version": "fake", "protocol": sp, "compatible": compatible, "endpoint_compatible": true,
                       "restart_needed": false, "server_binary_stale": false, "session": config.session],
            "update": ["restart_needed": false, "server_binary_stale": false],
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    /// Server-side protocol as the CLI would learn it from the live server.
    public func currentProtocol() -> Int { lock.lock(); defer { lock.unlock() }; return serverProtocol }
}
