// The recorder (ROADMAP L20): the traffic Conn depends on, as one Herdr version speaks it, kept as raw files that `HerdrReplayTests` replays.
//
//   ConnStreamTest record --session fm-lab-... --pane ID --out DIR --go FILE --done FILE
//
// Only a throwaway lab session is ever recorded (the name must start with `fm-lab-`): frames hold the text of a pane. The lab script (tools/herdr-stream-lab/run-lab.sh record)
// runs a fixed made-up script in the pane. What goes into DIR/<version>-p<protocol>/ is exactly what Herdr printed, line by line:
//   status.json          `herdr status --json`
//   snapshot.json        the `session.snapshot` reply, before the state change; snapshot-after.json after it
//   events.jsonl         the answer to `events.subscribe` (first line), then the events of the state change, as the store subscribes
//   stream.jsonl         `herdr terminal session observe`: a full frame, then the frames the script's updates cause
//   screen.txt           Herdr's own `pane.read` of the visible screen at the end: what the replayed stream must end on
//   manifest.json        version, protocol, pane, size, counts, the agent's state before and after
// The one thing it changes in the lab is the lab agent's state (`pane report-agent`, so the snapshot and the events differ). It refuses to write anything when a frame or the
// screen names the login, the host or the home folder (`RecordingScrub`); the structured files have those replaced by neutral words.
import Foundation
import ConnCore
import Darwin

enum Recorder {
    struct Refusal: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    private static func runHerdr(_ endpoint: HerdrEndpoint, _ args: [String]) -> (status: Int32, out: Data)? {
        guard let bin = endpoint.binaryPath else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["--session", endpoint.session] + args
        var env = ProcessInfo.processInfo.environment
        env["CONN_HERDR_SOCKET_DIR"] = endpoint.socketDirectory
        env.removeValue(forKey: "HERDR_SESSION")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }

    private static func rawReply(_ endpoint: HerdrEndpoint, method: String, params: [String: Any] = [:]) -> Data? {
        guard let sock = UnixLineSocket(path: endpoint.socketPath) else { return nil }
        defer { sock.close() }
        guard sock.writeLine(["id": "conn_\(method)", "method": method, "params": params]) else { return nil }
        return sock.readLine(timeout: 5)
    }

    /// `goFile` is made once the recorder is watching, which is what lets the pane script begin its updates; `doneFile` is what the script makes when it has finished them.
    static func record(endpoint: HerdrEndpoint, pane: String, outParent: URL, goFile: String, doneFile: String) throws -> [String: Any] {
        guard endpoint.session.hasPrefix("fm-lab-") else { throw Refusal("refusing: only a throwaway lab session (fm-lab-...) is recorded, never \(endpoint.session)") }
        guard HerdrEndpoint.validPaneID(pane) else { throw Refusal("invalid pane id") }
        let identity = RecordingScrub.Identity.current

        guard let statusRaw = HerdrCompatibility.probeRaw(endpoint: endpoint), let status = HerdrStatus(json: statusRaw) else { throw Refusal("herdr status --json gave nothing usable") }
        guard let snapRaw = rawReply(endpoint, method: "session.snapshot"), let snapObj = (try? JSONSerialization.jsonObject(with: snapRaw)) as? [String: Any],
              let snap = Snapshot(response: snapObj), let agent = snap.agent(pane) else { throw Refusal("no agent for \(pane) in the snapshot: the lab script must report one") }
        let size = snap.paneSizes[pane] ?? PaneSize(cols: 66, rows: 59)
        guard let args = ObserveProcessSource.arguments(session: endpoint.session, pane: pane, cols: size.cols, rows: size.rows) else { throw Refusal("cannot build the observe command") }

        // 1. The events: subscribed the way the store subscribes, read on a thread until told to stop.
        let lock = NSLock()
        var events: [Data] = []
        var stop = false
        let eventsDone = DispatchGroup()
        eventsDone.enter()
        guard let evSock = UnixLineSocket(path: endpoint.socketPath) else { throw Refusal("no socket for the lab session") }
        let sub: [String: Any] = ["id": "conn_events.subscribe", "method": "events.subscribe", "params": ["subscriptions": HerdrStore.subscriptions(for: snap.paneIDs)]]
        guard evSock.writeLine(sub), let ack = evSock.readLine(timeout: 10) else { throw Refusal("events.subscribe was not answered") }
        events.append(ack)
        Thread.detachNewThread {
            while true {
                lock.lock(); let done = stop; lock.unlock()
                if done { break }
                if let line = evSock.readLine(timeout: 0.3) { lock.lock(); events.append(line); lock.unlock() }
                else if !evSock.timedOut { break }
            }
            eventsDone.leave()
        }

        // 2. The stream: the observe child's lines, kept as they came.
        guard let bin = endpoint.binaryPath else { throw Refusal("herdr executable not found") }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: bin)
        child.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["CONN_HERDR_SOCKET_DIR"] = endpoint.socketDirectory
        env.removeValue(forKey: "HERDR_SESSION")
        child.environment = env
        let pipe = Pipe()
        child.standardOutput = pipe; child.standardError = FileHandle.nullDevice; child.standardInput = FileHandle.nullDevice
        var lines: [Data] = []
        var buf = LineBuffer()
        let streamDone = DispatchGroup()
        streamDone.enter()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; streamDone.leave(); return }
            let got = buf.append(d)
            lock.lock(); lines.append(contentsOf: got); lock.unlock()
        }
        do { try child.run() } catch { throw Refusal("cannot start the observe child: \(error)") }

        // 3. The pane script begins its updates now, and the lab agent's state changes with them: the snapshot and the events differ before and after.
        Thread.sleep(forTimeInterval: 1.0)
        guard FileManager.default.createFile(atPath: goFile, contents: Data()) else { child.terminate(); throw Refusal("cannot make the go file") }
        let seq = UInt64(time(nil)) + 10
        guard let changed = runHerdr(endpoint, ["pane", "report-agent", "--source", "conn-lab", "--agent", agent.harness, "--state", "idle", "--seq", "\(seq)", pane]), changed.status == 0 else {
            child.terminate(); throw Refusal("the lab agent's state could not be changed")
        }
        let finishBy = Date().addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: doneFile), Date() < finishBy { Thread.sleep(forTimeInterval: 0.1) }
        guard FileManager.default.fileExists(atPath: doneFile) else { child.terminate(); throw Refusal("the pane script did not finish its updates in 60 s") }
        Thread.sleep(forTimeInterval: 1.5)     // the last frames and events of the updates arrive

        // 4. The end: stop the stream and the events, then Herdr's own view of the screen.
        child.terminate()
        _ = streamDone.wait(timeout: .now() + 5)
        lock.lock(); stop = true; lock.unlock()
        evSock.shutdown()
        _ = eventsDone.wait(timeout: .now() + 5)
        evSock.close()
        guard let afterRaw = rawReply(endpoint, method: "session.snapshot") else { throw Refusal("no snapshot after the change") }
        let screen = (try? HerdrClient(endpoint: endpoint).readPane(pane, source: .visible, ansi: false)) ?? ""
        lock.lock(); let streamLines = lines; let eventLines = events; lock.unlock()

        // 5. Checks before anything is written.
        let frames = streamLines.compactMap { FrameCodec.decode($0) }
        guard frames.first?.full == true else { throw Refusal("the stream did not start with a full frame") }
        guard frames.count >= 4, frames.contains(where: { !$0.full }) else { throw Refusal("only \(frames.count) frames, or no changed-row frame: the pane script changed too little while recording (the replay tests need a full frame and at least three more); start the recorder earlier") }
        guard eventLines.count >= 2 else { throw Refusal("no event arrived after the state change") }
        var found: [String] = []
        for l in streamLines { for k in RecordingScrub.findings(inStreamLine: l, identity: identity) where !found.contains("frame: " + k) { found.append("frame: " + k) } }
        for k in RecordingScrub.findings(in: screen, identity: identity) { found.append("screen: " + k) }
        guard found.isEmpty else { throw Refusal("refusing to write: \(found.joined(separator: ", ")). A frame is never rewritten; fix what the lab pane prints") }

        func structured(_ d: Data) throws -> String {
            let s = RecordingScrub.scrubbed(String(decoding: d, as: UTF8.self), identity: identity)
            guard RecordingScrub.findings(in: s, identity: identity).isEmpty else { throw Refusal("a structured file still names someone after scrubbing") }
            return s
        }
        let dir = outParent.appendingPathComponent("\(status.clientVersion)-p\(status.serverProtocol)")
        guard !FileManager.default.fileExists(atPath: dir.path) else { throw Refusal("\(dir.lastPathComponent) already exists; record into a new folder") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        func jsonl(_ ls: [Data]) -> String { ls.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n" }
        try write("status.json", try structured(statusRaw).trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
        try write("snapshot.json", try structured(snapRaw) + "\n")
        try write("snapshot-after.json", try structured(afterRaw) + "\n")
        try write("events.jsonl", try structured(Data(jsonl(eventLines).utf8)))
        try write("stream.jsonl", jsonl(streamLines))
        try write("screen.txt", screen)
        let afterSnap = (try? JSONSerialization.jsonObject(with: afterRaw)).flatMap { $0 as? [String: Any] }.flatMap { Snapshot(response: $0) }
        let manifest: [String: Any] = [
            "herdrVersion": status.clientVersion, "protocol": status.serverProtocol, "recordedOn": ISO8601DateFormatter().string(from: Date()).prefix(10).description,
            "pane": pane, "paneCols": size.cols, "paneRows": size.rows, "harness": agent.harness,
            "stateBefore": agent.state.rawValue, "stateAfter": afterSnap?.agent(pane)?.state.rawValue ?? "unknown",
            "frames": frames.count, "fullFrames": frames.filter(\.full).count, "events": eventLines.count - 1,
            "note": "Recorded in a throwaway lab session whose pane ran tools/herdr-stream-lab/lab-screen.py: made-up text only. Replayed by HerdrReplayTests.",
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try (String(decoding: data, as: UTF8.self) + "\n").write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        return manifest.merging(["folder": dir.path]) { a, _ in a }
    }
}
