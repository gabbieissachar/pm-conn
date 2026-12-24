// `--ui-check` steps for the agent rows' "waiting on a macOS prompt" mark (README "Waiting on a macOS prompt"):
//
//   CONN_UI_CHECK_ONLY=privacy CONN_TEST_DEFAULTS=<name> ./run.sh --fixture --ui-check
//
// No step reads this Mac's own privacy log. The lines are made up in the three kinds' shape and fed to the watch directly (with a made-up clock, so half a second passes in a call) or printed by a
// stand-in program (a shell script this check writes in its own temporary folder, as `CONN_PRIVACY_LOG` would name it) to prove the child-process path: lines read as they come, the half-second look, the
// result line, and the reader ending. The pane of the asking process is found through the real client from the stand-in Herdr (`fake.set_pid`) and a made-up process table.
import AppKit
import ConnCore

@MainActor
enum PrivacyPromptCheck {
    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let line = sock.readLine(timeout: 5), let reply = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return false }
        return reply["error"] == nil
    }

    /// A log line in the shape of the three kinds (the format is understood from a public reference; nothing here is a real line).
    private static func json(_ message: String) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: ["eventMessage": message, "subsystem": "com.apple.TCC", "category": "access", "processImagePath": "/System/Library/PrivateFrameworks/TCC.framework/Support/tccd"])) ?? Data(), as: UTF8.self)
    }
    private static func ctx(_ id: String, _ service: String = "kTCCServiceSystemPolicyAppData") -> String { json("AUTHREQ_CTX: msgID=\(id), function=TCCAccessRequest, service=\(service), preflight=no") }
    private static func att(_ id: String, accessing: Int) -> String {
        json("AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={responsible={TCCDProcess: identifier=com.example.terminal, pid=3000, auid=501, euid=501, responsible_path=/Apps/Terminal, binary_path=/Apps/Terminal/bin}, accessing={TCCDProcess: identifier=find, pid=\(accessing), auid=501, euid=501, binary_path=/usr/bin/find}, requesting={TCCDProcess: identifier=find, pid=\(accessing), auid=501, euid=501, binary_path=/usr/bin/find}, },")
    }
    /// The shape with only the requesting process (this Mac's log has it for a few requests).
    private static func attRequestingOnly(_ id: String, requesting: Int) -> String {
        json("AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={requesting={TCCDProcess: identifier=find, pid=\(requesting), auid=501, euid=501, binary_path=/usr/bin/find}, },")
    }
    private static func res(_ id: String, _ value: Int = 2) -> String { json("AUTHREQ_RESULT: msgID=\(id), authValue=\(value), authReason=3") }

    static func run(model: AppModel, report said: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        func report(_ name: String, _ ok: Bool, _ detail: String = "") { said(name, ok, detail) }
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP the macOS prompt mark (needs the stand-in Herdr)"); return }
        let watch = model.privacyWatch
        let savedProviders = watch.providers, savedClock = watch.clock, savedSchedule = watch.schedule, savedAlive = watch.isAlive
        let savedSetting = AppModel.defaults.object(forKey: PrivacyPromptWatch.settingKey)
        defer {
            watch.providers = savedProviders; watch.clock = savedClock; watch.schedule = savedSchedule; watch.isAlive = savedAlive; watch.reset()
            if let v = savedSetting { AppModel.defaults.set(v, forKey: PrivacyPromptWatch.settingKey) } else { AppModel.defaults.removeObject(forKey: PrivacyPromptWatch.settingKey) }
        }
        watch.reset()
        // Three agents, each with a shell the stand-in Herdr names, and a made-up process table: a command (4001) and its child (4002) under the first shell, one under the second, a program of the person's own (9001) under none.
        let agents = Array(model.snapshot.agents.filter { $0.state == .working || $0.state == .idle }.prefix(3))
        guard agents.count == 3 else { report("the macOS prompt mark: three agents that are working or idle", false, "agents=\(agents.count)"); return }
        let shells: [Int32] = [1101, 1102, 1103]
        let told = zip(agents, shells).allSatisfy { fake(model, "fake.set_pid", ["pane_id": $0.pane, "pid": Int($1)]) }
        let table: [ProcessEdge] = [ProcessEdge(pid: 1101, ppid: 1), ProcessEdge(pid: 4001, ppid: 1101), ProcessEdge(pid: 4002, ppid: 4001), ProcessEdge(pid: 1102, ppid: 1), ProcessEdge(pid: 5001, ppid: 1102),
                                    ProcessEdge(pid: 1103, ppid: 1), ProcessEdge(pid: 9001, ppid: 1)]
        report("the stand-in Herdr is told each pane's shell", told)
        var t = 0.0
        let client = HerdrClient(endpoint: model.endpoint)
        watch.clock = { t }
        watch.schedule = { _, _ in }          // the looks are asked for by hand below
        watch.isAlive = { _ in true }         // the pids below are made up: the 5 s beat must not find them gone
        watch.providers = PrivacyPromptWatch.Providers(agents: { agents.map { ($0.pane, $0.name) } }, paneShell: { id in (try? client.paneProcess(id))?.shellPID }, table: { table })
        func hear(_ text: String, at: Double) { t = at; watch.hear(text, at: at) }
        func look(at: Double) async { t = at; await watch.look(at: at) }
        let a0 = agents[0], a1 = agents[1], a2 = agents[2]
        /// The words the sidebar row draws for the agent as it is shown now.
        func rowWords(_ a: Agent) -> String { model.rowStatus(for: model.snapshot.agent(a.pane) ?? a, now: Date()).words }
        let beforeWord = rowWords(a0), beforeOther = rowWords(a1)

        // 1. A request that waits: marked once it has lived half a second with no result, on the pane whose tree holds the asking process (a grandchild of the shell), and cleared by its result.
        hear(ctx("1.1"), at: 0); hear(att("1.1", accessing: 4002), at: 0.01)
        await look(at: 0.4)
        let early = watch.panes.isEmpty && watch.looks == 0
        await look(at: 0.5)
        let marked = watch.panes == [a0.pane]
        let word = rowWords(a0)
        let blocked = model.snapshot.agent(a0.pane)?.state == .blocked
        let others = rowWords(a1) == beforeOther
        report("a request with no result after half a second marks the pane of the asking process (a command under its shell), as needing you, and no other row", early && marked && word == "waiting on a macOS prompt" && blocked && others && beforeWord != word,
               "early=\(early) panes=\(watch.panes) word=\(word) blocked=\(blocked)")
        // Nothing a key could answer: the row has no answer strip (a key typed into the pane would reach the command, not macOS's dialog).
        let a0Marked = model.snapshot.agent(a0.pane)!
        report("a row marked only for a macOS prompt offers no answer keys, and a row Herdr calls blocked keeps them", !model.showsAnswerStrip(a0Marked) && !model.canAnswer(a0Marked) && model.snapshot.agents.filter { $0.state == .blocked && $0.id != a0.id }.allSatisfy { model.showsAnswerStrip($0) },
               "strip=\(model.showsAnswerStrip(a0Marked))")
        // The mark is a heuristic: it must not take the stop control away, and the gate judges the agent by Herdr's own word (working), so an answer key is refused and an interrupt is allowed.
        report("a row marked only for a macOS prompt keeps its stop control (Herdr says it is working) and the controls judge it by Herdr's state", a0.state == .working && a0Marked.state == .blocked && model.controlState(a0Marked).state == .working && model.canStop(a0Marked) == model.canStop(a0),
               "herdr=\(a0.state) shown=\(a0Marked.state) judged=\(model.controlState(a0Marked).state) canStop=\(model.canStop(a0Marked))")
        await wait(0.8)
        if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent("macos-prompt-row.png")) }
        hear(res("1.1", 2), at: 30)
        report("the result line takes the mark away and the row says what it said before", watch.panes.isEmpty && rowWords(a0) == beforeWord && model.snapshot.agent(a0.pane)?.state == a0.state, "panes=\(watch.panes) word=\(rowWords(a0))")

        // The attribution that names only the requesting process is found too.
        hear(ctx("1.2"), at: 35); hear(attRequestingOnly("1.2", requesting: 5001), at: 35.01)
        await look(at: 36)
        let requestingOnly = watch.panes == [a1.pane]
        hear(res("1.2", 0), at: 37)
        report("a request whose attribution names only the requesting process is found under its pane too", requestingOnly && watch.panes.isEmpty, "panes=\(watch.panes)")

        // Lines another process logged under the same subsystem are not believed: they mark nothing.
        func forged(_ message: String) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: ["eventMessage": message, "subsystem": "com.apple.TCC", "category": "access", "processImagePath": "/usr/bin/logger"])) ?? Data(), as: UTF8.self)
        }
        let heardBefore = watch.linesHeard
        hear(forged("AUTHREQ_CTX: msgID=1.9, function=TCCAccessRequest, service=kTCCServiceSystemPolicyAllFiles"), at: 38)
        hear(forged("AUTHREQ_ATTRIBUTION: msgID=1.9, attribution={accessing={TCCDProcess: identifier=find, pid=4002, auid=501, euid=501, binary_path=/usr/bin/find}, requesting={TCCDProcess: identifier=find, pid=4002}, },"), at: 38.01)
        await look(at: 39)
        report("request lines that another process logged under the same subsystem are not heard and mark nothing", watch.linesHeard == heardBefore && watch.panes.isEmpty, "heard=\(watch.linesHeard - heardBefore)")

        // 2. A request macOS answers at once (an earlier choice) never shows, and neither does one from a process under no pane, or one about the microphone.
        let looksBefore = watch.looks
        hear(ctx("2.1"), at: 40); hear(att("2.1", accessing: 4002), at: 40.002); hear(res("2.1"), at: 40.004)
        await look(at: 41)
        hear(ctx("2.2"), at: 50); hear(att("2.2", accessing: 9001), at: 50.01)
        await look(at: 51)
        hear(ctx("2.3", "kTCCServiceMicrophone"), at: 60); hear(att("2.3", accessing: 4002), at: 60.01)
        await look(at: 61)
        report("a request answered at once, one from a process under no pane and one about the microphone never mark a row", watch.panes.isEmpty && watch.looks == looksBefore + 1, "panes=\(watch.panes) looks=\(watch.looks - looksBefore)")
        hear(res("2.2"), at: 70)

        // 3. One search's several requests make one mark that goes with the last; two panes at once are both marked.
        for id in ["3.1", "3.2"] { hear(ctx(id), at: 100); hear(att(id, accessing: 4001), at: 100.01) }
        hear(ctx("3.3"), at: 100); hear(att("3.3", accessing: 5001), at: 100.01)
        await look(at: 101)
        let both = watch.panes == [a0.pane, a1.pane]
        hear(res("3.1"), at: 110); hear(res("3.3"), at: 110)
        let oneLeft = watch.panes == [a0.pane]
        hear(res("3.2"), at: 111)
        report("one search's requests make one mark that stays until the last is answered, and two panes waiting are both marked", both && oneLeft && watch.panes.isEmpty, "both=\(both) oneLeft=\(oneLeft) end=\(watch.panes)")

        // 4. The log reader ending leaves nothing marked for good.
        hear(ctx("4.1"), at: 200); hear(att("4.1", accessing: 4001), at: 200.01)
        await look(at: 201)
        let markedBeforeEnd = watch.panes == [a0.pane]
        watch.readerEnded()
        report("the log reader ending ends every wait: no row stays marked", markedBeforeEnd && watch.panes.isEmpty && rowWords(a0) == beforeWord, "before=\(markedBeforeEnd) after=\(watch.panes)")

        // 4b. A request heard while a look runs is looked for by the next pass at the time it is then, not at the time the first pass began (a stale time found it not yet half a second old and dropped it).
        watch.reset()
        let checkProviders = watch.providers
        let slowShells: [String: Int32] = [a0.pane: 1101, a1.pane: 1102, a2.pane: 1103]
        watch.providers = PrivacyPromptWatch.Providers(agents: { agents.map { ($0.pane, $0.name) } }, paneShell: { id in Thread.sleep(forTimeInterval: 0.3); return slowShells[id] }, table: { table })
        hear(ctx("4.2"), at: 300); hear(att("4.2", accessing: 4001), at: 300.01)
        let firstLook = Task { await watch.look(at: 300.6) }
        await wait(0.1)                                           // the first look is in flight now: each pane's shell takes 0.3 s to answer
        hear(ctx("4.3"), at: 300.7); hear(att("4.3", accessing: 5001), at: 300.71)
        t = 301.5
        await watch.look(at: 301.5)                               // asked for while the first runs: it only asks for another pass
        await firstLook.value
        let late = watch.panes == [a0.pane, a1.pane]
        hear(res("4.2"), at: 302); hear(res("4.3"), at: 302)
        watch.providers = checkProviders
        report("a request heard while a look runs is looked for by the next pass, by the clock of that pass", late && watch.panes.isEmpty, "panes=\(watch.panes)")

        // 4c. A request whose asking process has gone, with no result line (Ctrl-C at the command while its dialog was up), stops being a wait at the next beat; one whose process runs stays.
        watch.reset()
        var running: Set<Int32> = [4001, 5001]
        watch.isAlive = { running.contains($0) }
        hear(ctx("4.4"), at: 400); hear(att("4.4", accessing: 4001), at: 400.01)
        hear(ctx("4.5"), at: 400); hear(att("4.5", accessing: 5001), at: 400.01)
        await look(at: 401)
        let bothMarked = watch.panes == [a0.pane, a1.pane]
        watch.beat()
        let nothingYet = watch.panes == [a0.pane, a1.pane]
        running.remove(4001)
        watch.beat()
        let oneEnded = watch.panes == [a1.pane] && rowWords(a0) == beforeWord && rowWords(a1) == "waiting on a macOS prompt"
        running = []
        watch.beat()
        report("a mark ends at the next beat when its asking process has gone and no result line came, and stays while the process runs", bothMarked && nothingYet && oneEnded && watch.panes.isEmpty && rowWords(a1) == beforeOther,
               "both=\(bothMarked) steady=\(nothingYet) one=\(oneEnded) end=\(watch.panes)")
        watch.isAlive = { _ in true }

        // 5. The child-process path, with a stand-in program (what `CONN_PRIVACY_LOG` names): real clock, real half second, lines read as they come, the result line, and the end.
        watch.reset()
        watch.clock = savedClock; watch.schedule = savedSchedule
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conn-privacy-check-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("stand-in.sh")
        let body = """
        #!/bin/sh
        printf '%s\\n' '\(ctx("5.1"))'
        printf '%s\\n' '\(att("5.1", accessing: 4001))'
        sleep 2.5
        printf '%s\\n' '\(res("5.1", 0))'
        printf '%s\\n' '\(ctx("5.2"))'
        printf '%s\\n' '\(att("5.2", accessing: 5001))'
        sleep 2.5
        """
        try? body.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        watch.start(program: script.path, arguments: PrivacyLog.streamArguments)
        var sawFirst = false, firstCleared = false, sawSecond = false, ended = false
        for _ in 0..<80 where !sawFirst { if watch.panes == [a0.pane] { sawFirst = true } else { await wait(0.1) } }
        for _ in 0..<80 where !firstCleared { if sawFirst && !watch.panes.contains(a0.pane) { firstCleared = true } else { await wait(0.1) } }
        for _ in 0..<80 where !sawSecond { if watch.panes == [a1.pane] { sawSecond = true } else { await wait(0.1) } }
        for _ in 0..<100 where !ended { if watch.readerEnds == 1 && watch.panes.isEmpty { ended = true } else { await wait(0.1) } }
        report("a stand-in log program's lines are read as they come: the mark comes after half a second, goes with the result line, comes for the next request on another pane, and goes when the program ends",
               sawFirst && firstCleared && sawSecond && ended && !watch.isReading, "first=\(sawFirst) cleared=\(firstCleared) second=\(sawSecond) ended=\(ended) heard=\(watch.linesHeard)")

        // 6. A program that cannot start ends the watch quietly; a scripted launch with no stand-in never runs the real log.
        watch.reset()
        watch.start(program: folder.appendingPathComponent("no-such-program").path, arguments: PrivacyLog.streamArguments)
        report("a log program that cannot start ends the watch quietly", watch.readerEnds == 1 && !watch.isReading && watch.panes.isEmpty && watch.linesHeard == 0, "ends=\(watch.readerEnds)")
        AppModel.defaults.set(true, forKey: PrivacyPromptWatch.settingKey)
        let standIn = ProcessInfo.processInfo.environment["CONN_PRIVACY_LOG"]
        model.startPrivacyWatch()
        report("with the setting on, a scripted launch that has no stand-in never runs the real log", standIn != nil || !watch.isReading, "reading=\(watch.isReading) standIn=\(standIn ?? "none")")
        watch.stop()
        report("the menu's setting is read from the settings (it is what the app starts from)", model.macOSPromptWatchOn, "")
        model.setMacOSPromptWatch(false)
        report("turning it off stops the watch and saves the choice", !model.macOSPromptWatchOn && !watch.isReading && AppModel.defaults.bool(forKey: PrivacyPromptWatch.settingKey) == false, "")
    }
}
