// `--ui-check` steps for the client view of another machine (multi-machine slice H4; README "Herdr client mode"), against stand-ins only: the stand-in ssh carries each machine's tunnel to a
// stand-in Herdr of `run.sh --fixture`, and the stand-in `tools/fake-herdr-remote.py` plays `herdr --remote`. No real ssh or herdr starts.
//
//   CONN_REMOTE_SSH=$PWD/tools/fake-ssh-relay.py CONN_REMOTE_HERDR_BIN=$PWD/tools/fake-herdr-remote.py CONN_LINKS_FILE=$PWD/tools/remote-client-links.json \
//     CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=remote-client ./run.sh --fixture --fixture-machines 3 --ui-check
//        (`CONN_UI_CHECK_SHOT_DIR=DIR` also writes the pictures of the client view: not attached, attached, ended)
//
// The links file names two machines, `mbp` (the stand-in session `fake-m2`) and `box` (`fake-m3`). What it proves: no client at launch, on a selection, on a jump or on a sidebar click; the
// click on Attach starts one with exactly `--remote <alias> --session <far>`; a move on a remote agent types the keys worked out from that machine's snapshot into that machine's pty only;
// Stop ends one client and leaves the other; a client that ends by itself says so with its last line; and none is left after the stop of all.
import SwiftUI
import ConnCore

@MainActor
enum RemoteClientCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard let dir = model.config.socketDir, let mbp = model.machines.first(where: { $0.id.rawValue == "mbp" }), let box = model.machines.first(where: { $0.id.rawValue == "box" }),
              mbp.tunnel != nil, box.tunnel != nil, ProcessInfo.processInfo.environment["CONN_REMOTE_HERDR_BIN"] != nil, model.remoteHerdrBinary != nil else {
            print("ui-check: SKIP the remote client view (needs the launch named at the top of RemoteClientCheck.swift)"); return
        }
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        func shot(_ name: String) async {
            model.toastText = nil; model.toastDetail = nil
            await wait(0.3)
            if let d = shots { await Capture.window(to: d.appendingPathComponent(name), webSnapshots: false) }
        }
        func file(_ far: String, _ name: String) -> URL { URL(fileURLWithPath: dir).appendingPathComponent(far).appendingPathComponent(name) }
        /// The stand-in's log of one far session.
        func records(_ far: String) -> [[String: Any]] {
            let text = (try? String(contentsOf: file(far, "remote-client.log"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }
        func starts(_ far: String) -> [[String: Any]] { records(far).filter { $0["argv"] != nil } }
        func typed(_ far: String) -> String { records(far).compactMap { $0["keys"] as? String }.joined() }
        func standIns() -> [String] {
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
                return f.count == 3 && String(f[1]) == me && f[2].contains("fake-herdr-remote")
            }
        }
        // A fixture folder outlives a run: start from empty logs.
        for far in ["fake-m2", "fake-m3"] {
            try? Data().write(to: file(far, "remote-client.log"))
            try? Data().write(to: file(far, "remote-client.mode"))
        }
        let savedMode = model.mode, savedAgentView = model.agentViewEnabled
        defer { model.agentViewEnabled = savedAgentView; model.mode = savedMode }
        // The default a person has: the Agent view off, so a jump lands on the Herdr client view.
        model.agentViewEnabled = false

        let up = await until { mbp.isLive && box.isLive && mbp.shownSnapshot.agents.count > 2 && box.shownSnapshot.agents.count > 2 }
        report("remote client: both machines are up through their stand-in tunnels", up, "mbp=\(mbp.link) box=\(box.link)")
        guard up else { return }
        report("remote client: none at launch", model.remoteClients.isEmpty && starts("fake-m2").isEmpty && starts("fake-m3").isEmpty, "clients=\(model.remoteClients.count)")

        // Selection, jump and sidebar click start nothing.
        let agents = mbp.shownSnapshot.agents
        model.select(agents[0].id); await wait(0.5)
        model.sidebarOpenAgent(agents[1]); await wait(0.5)
        model.sidebarOpenWorkspace(agents[0].workspaceID); await wait(0.5)
        report("remote client: a jump, a sidebar click and a space click start nothing, and the client view is that machine's",
               model.remoteClients.isEmpty && starts("fake-m2").isEmpty && !model.fallback.running && model.mode == .herdr && model.clientViewMachine === mbp,
               "clients=\(model.remoteClients.count) view=\(model.clientViewMachine.id) mode=\(model.mode.rawValue)")
        await shot("remote-client-attach.png")

        // The click on Attach.
        model.attachRemoteClient(machine: mbp.id)
        let started = await until { starts("fake-m2").count == 1 && model.remoteClients[mbp.id]?.terminal.running == true }
        let argv = starts("fake-m2").first?["argv"] as? [String] ?? []
        report("remote client: Attach starts one with exactly the closed command", started && argv == ["--remote", "standin", "--session", "fake-m2"], "argv=\(argv)")
        let names = Set(starts("fake-m2").first?["env"] as? [String] ?? [])
        report("remote client: its environment names the client config and no session or pane of this Mac",
               names.contains("TERM") && names.contains("HERDR_CONFIG_PATH") && names.isDisjoint(with: ["HERDR_SESSION", "HERDR_SOCKET_PATH", "HERDR_PANE_ID", "HERDR_ENV"]),
               "herdr=\(names.filter { $0.hasPrefix("HERDR") }.sorted())")
        model.attachRemoteClient(machine: mbp.id); await wait(0.5)
        report("remote client: a second click while it runs starts no second one", starts("fake-m2").count == 1 && standIns().count == 1, "starts=\(starts("fake-m2").count)")
        report("remote client: the other machine has none", model.remoteClients[box.id] == nil && starts("fake-m3").isEmpty, "")
        await shot("remote-client-running.png")

        // A move types that machine's keys into that machine's pty.
        _ = await until(10) { model.remoteClients[mbp.id]?.terminal.takesNavigation == true }
        guard let keymap = model.remoteClients[mbp.id]?.keymap else { report("remote client: the client's keys were read", false, model.remoteClients[mbp.id]?.keymapProblem ?? "none"); return }
        func hex(_ stages: [HerdrClientNavigation.Stage]) -> String { stages.flatMap(\.chunks).joined().map { String(format: "%02x", $0) }.joined() }
        let target = mbp.shownSnapshot.agents[2]
        let expected = (try? HerdrClientNavigation.plan(to: .tab(target.tabID), in: mbp.shownSnapshot, keymap: keymap)).map(hex) ?? "no plan"
        model.select(target.id)
        _ = await until(10) { !model.herdrNavigating && typed("fake-m2").count >= expected.count }
        await wait(0.3)
        let focus = await Task.detached { [endpoint = mbp.endpoint] in (try? HerdrClient(endpoint: endpoint).snapshot())?.focusedTabID }.value
        report("remote client: a move types the keys of that machine's snapshot and the far session follows", typed("fake-m2") == expected && focus == target.tabID && model.selectedRef == target.id,
               "typed=\(typed("fake-m2")) expected=\(expected) focus=\(focus ?? "-") toast=\(model.toastText ?? "none")")

        // A machine that is not attached gets no keys, and nothing goes to the attached one.
        let before = typed("fake-m2")
        model.select(box.shownSnapshot.agents[1].id); await wait(1)
        report("remote client: an agent of a machine with no client types nothing anywhere and shows that machine's Attach button",
               typed("fake-m2") == before && typed("fake-m3").isEmpty && !model.fallback.running && model.clientViewMachine === box, "view=\(model.clientViewMachine.id)")
        model.attachRemoteClient(machine: box.id)
        _ = await until { starts("fake-m3").count == 1 && model.remoteClients[box.id]?.terminal.running == true }
        report("remote client: each machine has its own", standIns().count == 2, "stand-ins=\(standIns().count)")

        model.remoteClients[mbp.id]?.terminal.stop()
        let stopped = await until(10) { model.remoteClients[mbp.id]?.terminal.running == false && standIns().count == 1 }
        report("remote client: Stop ends that machine's client and leaves the other and the tunnel",
               stopped && model.remoteClients[box.id]?.terminal.running == true && mbp.isLive && model.remoteClients[mbp.id]?.terminal.endedByItself == false, "stand-ins=\(standIns().count)")

        // While ssh may be asking something (nothing drawn by Herdr yet), no key is typed.
        try? Data("ask".utf8).write(to: file("fake-m2", "remote-client.mode"))
        model.select(agents[0].id)
        let typedBefore = typed("fake-m2"), startsBefore = starts("fake-m2").count
        model.attachRemoteClient(machine: mbp.id)
        _ = await until { starts("fake-m2").count == startsBefore + 1 }
        await wait(0.5)
        model.select(agents[2].id); await wait(1)
        model.sidebarOpenAgent(agents[1]); await wait(1)
        let sent = model.remoteClients[mbp.id]?.terminal.sendNavigation([0x02]) == true      // a stage of a move that was already under way
        await wait(0.5)
        report("remote client: before Herdr draws, a move selects the agent and types nothing into the pty",
               !sent && typed("fake-m2") == typedBefore && model.selectedRef == agents[1].id && model.clientViewMachine === mbp && model.remoteClients[mbp.id]?.terminal.running == true,
               "typed=\(typed("fake-m2").dropFirst(typedBefore.count))")
        model.remoteClients[mbp.id]?.terminal.stop()
        _ = await until(10) { model.remoteClients[mbp.id]?.terminal.running == false }

        // It ends by itself: the notice, with the last line.
        try? Data("fail".utf8).write(to: file("fake-m2", "remote-client.mode"))
        model.select(agents[0].id)
        model.attachRemoteClient(machine: mbp.id)
        let ended = await until(15) { model.remoteClients[mbp.id]?.terminal.endedByItself == true }
        let why = model.remoteClients[mbp.id]?.terminal.failureText ?? "none"
        report("remote client: one that ends by itself says so with its last line", ended && why.contains("Connection refused"), "why=\(why)")
        await shot("remote-client-ended.png")
        try? Data().write(to: file("fake-m2", "remote-client.mode"))

        model.stopRemoteClients()
        let none = await until(10) { standIns().isEmpty }
        report("remote client: none is left after the stop of all", none, "stand-ins=\(standIns())")
    }
}
