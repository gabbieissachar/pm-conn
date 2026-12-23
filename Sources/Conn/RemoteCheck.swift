// `--ui-check` steps for a remote Herdr session (README "A remote Herdr session"), against stand-ins only: the stand-in ssh (`tools/fake-ssh-relay.py`, named by CONN_REMOTE_SSH, which a scripted launch
// reads and a person's own launch ignores) relays to the stand-in Herdr that `run.sh --fixture` serves. No real ssh starts, and nothing under ~/.ssh is read.
//
//   CONN_REMOTE_SSH=$PWD/tools/fake-ssh-relay.py CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=remote ./run.sh --fixture --remote mbp=standin:fake --ui-check
//        (`CONN_UI_CHECK_SHOT_DIR=DIR` also writes the pictures of the status bar, up and down)
//
// What it proves: the sidebar shows the remote machine's agents through the tunnel; the status line reads `mbp - tunnel up - Herdr sending: off`; sending is off and a write is refused by Conn's own policy; sending
// turned on is remembered for this machine, is off while the tunnel is down and comes back with it; a remote agent's working folder is not offered to this Mac; no
// Herdr client pane and no observe child was started for the machine (its panes are text, read with `pane.read`); a killed tunnel shows a red state with a Reconnect button and comes back by itself, live,
// with a new process; a wake or Reconnect starts it over; and a quit leaves no ssh child and no socket behind.
import SwiftUI
import ConnCore

@MainActor
enum RemoteCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard let remote = model.remote, let socket = remote.localSocketPath, model.endpoint.isRemote else {
            print("ui-check: SKIP remote machine (needs a launch with --remote and CONN_REMOTE_SSH set to tools/fake-ssh-relay.py)"); return
        }
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        func until(_ timeout: Double = 20, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func line() -> String { RemoteStatusText.line(id: remote.id, state: remote.state, alias: remote.alias, sending: model.writesEnabled) }
        func shot(_ name: String) async {
            model.toastText = nil; model.toastDetail = nil
            if let dir = shots { await Capture.window(to: dir.appendingPathComponent(name), webSnapshots: false) }
        }
        /// The children of this app whose command line contains `word`.
        func children(_ word: String) -> [String] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/ps")
            p.arguments = ["-axo", "pid=,ppid=,command="]
            let out = Pipe()
            p.standardOutput = out
            guard (try? p.run()) != nil else { return [] }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let me = "\(getpid())"
            return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter {
                let f = $0.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                return f.count == 3 && String(f[1]) == me && f[2].contains(word)
            }
        }

        let up = await until { remote.state.isUp && model.store.link == .live && model.snapshot.agents.count > 3 }
        model.disableWrites()      // an earlier run in the same test settings may have left a choice
        report("the remote machine's agents are in the sidebar through the tunnel, and the tunnel is up", up,
               "state=\(remote.state) link=\(model.store.link) agents=\(model.snapshot.agents.count)")
        report("the status line reads the machine, the tunnel state and Herdr sending off", line().hasPrefix("mbp \u{00b7} tunnel up") && line().hasSuffix("\u{00b7} Herdr sending: off"), line())
        await shot("remote-up.png")

        report("the endpoint is the tunnel of the machine: its session is machine-instance, it is no stand-in and it has no local herdr",
               model.endpoint.remoteMachine == "mbp" && model.endpoint.session.hasPrefix("mbp-") && !model.endpoint.isStandIn && model.endpoint.binaryPath == "",
               "session=\(model.endpoint.session) bin=\(model.endpoint.binaryPath ?? "nil")")
        report("the tunnel's socket is in a private folder and its path is short",
               socket.utf8.count <= 100 && FileManager.default.fileExists(atPath: socket) && ((try? FileManager.default.attributesOfItem(atPath: (socket as NSString).deletingLastPathComponent)[.posixPermissions] as? Int) ?? 0) == 0o700,
               socket)

        // Sending is off at the launch, and a write is refused by Conn's own policy before any request leaves.
        var refused = false
        if let a = model.snapshot.agents.first { do { try model.client.sendInput(pane: a.pane, text: "x") } catch HerdrError.writeRefused { refused = true } catch {} }
        report("sending is off and a write is refused by Conn's own policy", !model.writesEnabled && refused, "writesEnabled=\(model.writesEnabled) refused=\(refused)")

        // A click on an agent shows its text pane; no client was attached and no observe child was started.
        if let a = model.snapshot.prioritized.first { model.select(a.id) }
        let live = await until { model.primary.state == .live }
        report("a click on an agent shows its pane as text read through the tunnel", live && !model.streamVerdict.allowsStream, "primary=\(model.primary.state) stream=\(model.streamVerdict.allowsStream)")
        report("no Herdr client pane was started and the launch is on the Agent view", !model.fallback.running && model.mode == .agent, "client=\(model.fallback.running) mode=\(model.mode.rawValue)")
        report("no observe child was started for the machine", children("terminal session observe").isEmpty, "\(children("terminal session observe"))")
        model.refreshSessionList()
        await wait(1.5)
        report("a remote copy never reads this Mac's Herdr session list", model.sessionRows.isEmpty && model.sessionListFailure == nil, "rows=\(model.sessionRows.count) failure=\(model.sessionListFailure ?? "none")")
        report("the session chooser does not switch a remote copy", model.chooseSession("fake-b") == false && model.endpoint.remoteMachine == "mbp", "endpoint=\(model.endpoint.session)")

        // A remote agent's working folder is a path on the other Mac: never offered to this one.
        report("a remote agent has no working folder to open or look for on this Mac",
               !model.snapshot.agents.isEmpty && model.snapshot.agents.allSatisfy { model.localFolder(of: $0) == nil } && model.selectedLocalFolder == nil,
               "agents=\(model.snapshot.agents.count) selected=\(model.selectedLocalFolder ?? "none")")

        // Sending turned on is remembered for this machine; it is off while the tunnel is down and comes back with it.
        let machine = model.primaryMachine
        model.enableWrites()
        let saved = SendingMemory.load(from: AppModel.defaults, key: model.sendingMemoryKey)
        report("turning sending on for the remote machine turns it on and remembers it", model.writesEnabled && saved[machine.id.rawValue] != nil && model.sendingQuestion(machine.id).contains("mbp"),
               "on=\(model.writesEnabled) saved=\(saved.keys.sorted())")

        // A killed tunnel: red, a Reconnect button, back by itself with a new process.
        guard let first = remote.childProcessID else { report("the tunnel has a process to kill", false, "none"); return }
        kill(first, SIGKILL)
        let down = await until(10) { !remote.state.isUp && model.store.link != .live }
        report("a killed tunnel shows a red state with Reconnect, and the store is reconnecting", down && remote.state.offersReconnect, "state=\(remote.state) link=\(model.store.link)")
        report("the status line says it is not reachable", line().contains("not reachable since"), line())
        let offWhileDown = await until(10) { !model.writesEnabled }
        report("sending is off while the tunnel is down, and the saved choice can still be forgotten", offWhileDown && model.savedSendingNotInForce == [machine.id],
               "on=\(model.writesEnabled) saved=\(model.savedSendingNotInForce)")
        await shot("remote-down.png")
        let back = await until(30) { remote.state.isUp && model.store.link == .live && model.snapshot.agents.count > 3 }
        report("the tunnel comes back by itself, live again, with a new process", back && remote.childProcessID != nil && remote.childProcessID != first,
               "state=\(remote.state) link=\(model.store.link) pid \(first) -> \(remote.childProcessID.map(String.init) ?? "none")")

        let restored = await until(20) { model.writesEnabled }
        report("sending comes back with the tunnel, for the same machine", restored, "on=\(model.writesEnabled)")
        model.disableWrites()
        report("turning it off forgets it", !model.writesEnabled && SendingMemory.load(from: AppModel.defaults, key: model.sendingMemoryKey)[machine.id.rawValue] == nil, "on=\(model.writesEnabled)")

        // Reconnect (also what a wake from sleep does): a new process without waiting.
        let before = remote.childProcessID
        remote.reconnect()
        let again = await until(30) { remote.state.isUp && remote.childProcessID != nil && remote.childProcessID != before }
        report("Reconnect starts the tunnel over with a new process", again, "pid \(before.map(String.init) ?? "none") -> \(remote.childProcessID.map(String.init) ?? "none")")

        // A quit (what `shutdown` does): no ssh child, no socket.
        guard let last = remote.childProcessID else { report("the tunnel has a process to end", false, "none"); return }
        remote.stop()
        report("a quit leaves no ssh child and no socket", !ProcessProbe.isAlive(last) && children("fake-ssh-relay.py").isEmpty && !FileManager.default.fileExists(atPath: socket),
               "alive=\(ProcessProbe.isAlive(last)) children=\(children("fake-ssh-relay.py")) socket=\(FileManager.default.fileExists(atPath: socket))")
    }
}
