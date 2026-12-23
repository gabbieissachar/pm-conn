import Testing
import Foundation
import ConnCore

/// The lab-only proof of the sidebar's truth (README "The sidebar", ROADMAP L8, L22, L7, L16): the real store, the real marks, ladder, return diff and seen marks, against REAL
/// Herdr in a throwaway lab session, never against a person's own session.
///
/// Skipped unless `CONN_HERDR_LAB_TRUTH_SESSION` names a session called `fm-lab-...` (any other name is refused), `CONN_HERDR_LAB_TRUTH_PANES` lists the two lab panes as
/// `a=pane,b=pane`, and `CONN_HERDR_LAB_HELPER` is the firstmate lab helper. `tools/herdr-truth-lab/run-lab.sh` makes all of it and tears the session down. The suite drives the lab
/// only through the helper: `run` for `pane report-agent`, and `stop` and `provision` for the one deliberate stop and restart. It never calls Herdr by any other door, makes no focus call
/// and writes nothing to a pane.
///
/// What it settles that the stand-in Herdr cannot: that the counters decode from the real snapshot, that a real `done` carries a `completion_seq` and clears only by a client's focus
/// (Conn makes none, so a seen mark is what hides it), that a state report moves that pane's heard time and no other, what the sidebar reads when the real server stops (the first failed
/// hop is the socket, every row is last known), and what comes back after a real restart (the panes, not the agents). It prints a `lab:` line for each fact, so the run is its own record.
enum HerdrTruthLab {
    static var session: String? {
        guard let s = ProcessInfo.processInfo.environment["CONN_HERDR_LAB_TRUTH_SESSION"],
              s.range(of: "^fm-lab-[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { return nil }
        return s
    }
    static var requested: Bool { ProcessInfo.processInfo.environment["CONN_HERDR_LAB_TRUTH_SESSION"] != nil }
    static var helper: String? {
        guard let h = ProcessInfo.processInfo.environment["CONN_HERDR_LAB_HELPER"], h.hasSuffix("fm-herdr-lab.sh"), FileManager.default.isExecutableFile(atPath: h) else { return nil }
        return h
    }
    static var panes: [String: String] {
        var out: [String: String] = [:]
        for part in (ProcessInfo.processInfo.environment["CONN_HERDR_LAB_TRUTH_PANES"] ?? "").split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, HerdrEndpoint.validPaneID(kv[1]) { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// One call of the lab helper, the only door to the lab session. `args` is `run <session> <herdr arguments>`, `stop <session>` or `provision <session>`.
    @discardableResult
    static func helper(_ args: [String], timeout: TimeInterval = 90) -> (status: Int32, output: String) {
        guard let path = helper else { return (127, "no helper") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (127, "\(error)") }
        let end = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate(); return (124, "timed out") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

@Suite("The sidebar's truth against a real Herdr lab session", .enabled(if: HerdrTruthLab.requested), .serialized) @BlockingTests struct HerdrTruthLabTests {
    @Test func realHerdrCountersMarksSeenAndARealStopAndRestart() throws {
        let lab = try #require(HerdrTruthLab.session, "CONN_HERDR_LAB_TRUTH_SESSION must name a session called fm-lab-...")
        _ = try #require(HerdrTruthLab.helper, "CONN_HERDR_LAB_HELPER must be the firstmate lab helper (fm-herdr-lab.sh)")
        let panes = HerdrTruthLab.panes
        let a = try #require(panes["a"], "a lab pane `a`"), b = try #require(panes["b"], "a lab pane `b`")
        var seq = Int(Date().timeIntervalSince1970)
        func report(_ pane: String, _ state: String) {
            seq += 1
            let r = HerdrTruthLab.helper(["run", lab, "pane", "report-agent", "--source", "conn-lab", "--agent", "claude", "--state", state, "--seq", "\(seq)", pane])
            #expect(r.status == 0, "report-agent \(state) on \(pane): \(r.output)")
        }

        let endpoint = HerdrEndpoint(session: lab)
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.backoffInitial = 0.3; store.backoffMax = 1; store.pingInterval = 2
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live }, "the lab session answers")
        let snap = try HerdrClient(endpoint: endpoint).snapshot()
        print("lab: herdr \(snap.herdrVersion ?? "?") protocol \(snap.protocolVersion.map(String.init) ?? "?"), session \(lab)")

        // The counters decode from the real snapshot.
        report(a, "working"); report(b, "working")
        #expect(waitUntil(30) { store.snapshot.agent(a)?.state == .working && store.snapshot.agent(b)?.state == .working })
        let wa = try #require(store.snapshot.agent(a)), wb = try #require(store.snapshot.agent(b))
        print("lab: counters on working agents: \(a) state_change_seq=\(wa.stateChangeSeq.map(String.init) ?? "nil") completion_seq=\(wa.completionSeq.map(String.init) ?? "nil"); \(b) state_change_seq=\(wb.stateChangeSeq.map(String.init) ?? "nil")")
        #expect(wa.stateChangeSeq != nil && wb.stateChangeSeq != nil && wa.stateChangeSeq != wb.stateChangeSeq, "each pane holds the number of its own last change")
        #expect(wa.completionSeq == nil, "work is not complete while the agent works")

        // A state report moves that pane's heard time and no other pane's.
        let heardB = try #require(store.heardAt(b))
        Thread.sleep(forTimeInterval: 1.1)
        report(a, "idle")
        #expect(waitUntil(30) { store.snapshot.agent(a)?.state == .done || store.snapshot.agent(a)?.state == .idle })
        let heardA = try #require(store.heardAt(a))
        print("lab: a state report moved the pane's heard time by \(String(format: "%.1f", heardA.timeIntervalSince(heardB))) s past an untouched pane's")
        #expect(heardA > heardB && store.heardAt(b) == heardB, "a report for A moves A and leaves B")

        // A real `done` (an unfocused pane that finished) has a finish number, and a seen mark hides it without any call to Herdr.
        let done = try #require(store.snapshot.agent(a))
        print("lab: real finish: state=\(done.state.label) state_change_seq=\(done.stateChangeSeq.map(String.init) ?? "nil") completion_seq=\(done.completionSeq.map(String.init) ?? "nil")")
        #expect(done.state == .done && done.completionSeq != nil, "an unfocused pane that finished is done and carries a completion_seq")
        var marks = SeenMarks()
        let marked = marks.markSeen(done, herdrSession: lab)
        #expect(marked)
        let shown = store.snapshot.showingSeen(marks, herdrSession: lab)
        #expect(shown.agent(a)?.state == .idle, "a seen mark shows the finish as idle")
        // The mark is Conn's own: Herdr still says done, and stays saying it (no focus call was made).
        Thread.sleep(forTimeInterval: 1.5)
        #expect(store.snapshot.agent(a)?.state == .done, "Herdr's own record is untouched")
        let stillSeen = marks.observe(store.snapshot.agents, herdrSession: lab)
        #expect(!stillSeen && marks.isSeen(done, herdrSession: lab), "the same finish stays seen")
        // A second finish is a new number and shows again.
        report(a, "working")
        #expect(waitUntil(30) { store.snapshot.agent(a)?.state == .working })
        report(a, "idle")
        #expect(waitUntil(30) { store.snapshot.agent(a)?.state == .done && store.snapshot.agent(a)?.completionSeq != done.completionSeq })
        let second = try #require(store.snapshot.agent(a))
        _ = marks.observe(store.snapshot.agents, herdrSession: lab)
        print("lab: second finish: completion_seq \(done.completionSeq.map(String.init) ?? "nil") -> \(second.completionSeq.map(String.init) ?? "nil"); the first mark \(marks.isSeen(second, herdrSession: lab) ? "still hides it (BAD)" : "no longer hides it")")
        #expect(!marks.isSeen(second, herdrSession: lab) && store.snapshot.showingSeen(marks, herdrSession: lab).agent(a)?.state == .done, "a second finish shows again")
        // Mark the second finish seen again: the restart below must take this mark away.
        let remarked = marks.markSeen(second, herdrSession: lab)
        #expect(remarked && marks.isSeen(second, herdrSession: lab))
        report(b, "blocked")
        #expect(waitUntil(30) { store.snapshot.agent(b)?.state == .blocked })
        var untouched = SeenMarks()
        let blockedAgent = try #require(store.snapshot.agent(b))
        let blockedMarked = untouched.markSeen(blockedAgent, herdrSession: lab)
        #expect(!blockedMarked, "a blocked agent can never be marked seen")

        // The real server stops: reconnecting, the first failed hop is the socket, every row is last known.
        let beforeStop = store.snapshot
        let stopped = HerdrTruthLab.helper(["stop", lab])
        #expect(stopped.status == 0, "stop: \(stopped.output)")
        #expect(waitUntil(30) { if case .reconnecting = store.link { return true } else { return false } })
        #expect(waitUntil(30) { store.failure?.hop == .herdrSocket }, "the first failed hop is the Herdr socket once the retry finds no socket")
        let down = LadderInputs.all(link: store.link, failure: store.failure, primary: .idle, secondary: .idle, verdict: .ok, reader: .notOpened, organizer: .notOpened, fixture: false)
        var tracker = LinkLadderTracker()
        let ladder = tracker.update(down, now: Date())
        print("lab: after stop: link=\(store.link) ladder: \(ladder.hops.map { "\($0.hop.title)=\($0.status.word)" }.joined(separator: ", ")); headline: \(ladder.headline(now: Date()) ?? "-")")
        #expect(ladder.firstFailed?.hop == .herdrSocket && ladder.state(.herdrSession)?.status.kind == .unchecked)
        let marksDown = store.snapshot.agents.map { AgentMarks.classify(state: $0.state, heardAt: store.heardAt($0.pane), link: store.link, linkSince: store.linkSince, now: Date()) }
        #expect(!marksDown.isEmpty && marksDown.allSatisfy { if case .lastKnown = $0 { return true } else { return false } }, "every row is last known while the server is down")
        print("lab: rows while down: \(store.snapshot.agents.map { AgentRowStatus.make(agent: $0, mark: AgentMarks.classify(state: $0.state, heardAt: store.heardAt($0.pane), link: store.link, linkSince: store.linkSince, now: Date()), promptShown: false, now: Date()).detail ?? "-" })")

        // The real server starts again: live, the panes are back and the agents are not, until one reports.
        let started = HerdrTruthLab.helper(["provision", lab])
        #expect(started.status == 0, "provision after stop: \(started.output)")
        #expect(waitUntil(60) { store.link == .live })
        #expect(waitUntil(30) { store.failure == nil })
        let after = store.snapshot
        print("lab: after restart: panes=\(after.paneIDs.count) (before \(beforeStop.paneIDs.count)), agents=\(after.agents.count) (before \(beforeStop.agents.count))")
        #expect(after.agents.isEmpty && Set(after.paneIDs).isSuperset(of: [a, b]), "the panes came back and their agents did not")
        let loss = try #require(store.lastLoss)
        let empty = AgentReturn.diff(before: loss.snapshot.agents, after: after.agents)
        #expect(empty.returned.isEmpty && empty.notFound.count == loss.snapshot.agents.count, "with no agent reporting, everyone is not found")
        report(a, "working")
        #expect(waitUntil(30) { store.snapshot.agent(a) != nil })
        let some = AgentReturn.diff(before: loss.snapshot.agents, after: store.snapshot.agents)
        print("lab: after one agent reported again: returned=\(some.returned.map(\.id)) notFound=\(some.notFound.map(\.id))")
        #expect(some.returned.map(\.pane) == [a] && some.notFound.map(\.pane).contains(b))
        // The mark of the second finish is gone with the agents (a pane that came back reports `working`, not `done`): a restart never leaves a seen mark behind.
        #expect(!marks.isEmpty, "the mark was still held before the restart was observed")
        let droppedAtRestart = marks.observe(store.snapshot.agents, herdrSession: lab)
        #expect(droppedAtRestart && marks.isEmpty)
    }
}
