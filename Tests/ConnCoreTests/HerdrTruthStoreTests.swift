// The sidebar-truth rows against the stand-in Herdr over a real socket: the sequence fields, the stand-in's outage, and what the store hears and when.
// Every test names its own stand-in directory: this session's environment points at the real Herdr sessions folder.
import Testing
import Foundation
@testable import ConnCore
import FakeHerdrKit

/// A clock a test moves by hand; the store reads it from another thread.
private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}

private func isReconnecting(_ l: HerdrStore.Link) -> Bool { if case .reconnecting = l { return true } else { return false } }

private func fake(_ endpoint: HerdrEndpoint, _ method: String, _ params: [String: Any] = [:]) {
    _ = try? HerdrClient(endpoint: endpoint).rawCall(method: method, params: params)
}

@Suite("HerdrTruthModel") struct HerdrTruthModelTests {
    private func response(_ agents: [[String: Any]]) -> [String: Any] {
        ["result": ["type": "session_snapshot", "snapshot": ["protocol": 22, "panes": [[String: Any]](), "agents": agents]]]
    }

    @Test func theSequenceFieldsDecodeWhenPresentAndAreNilWhenNullOrMissing() {
        let snap = Snapshot(response: response([
            ["pane_id": "w1:p1", "agent": "claude", "agent_status": "done", "state_change_seq": 7, "completion_seq": 7],
            ["pane_id": "w1:p2", "agent": "claude", "agent_status": "idle", "state_change_seq": 9, "completion_seq": NSNull()],
            ["pane_id": "w1:p3", "agent": "claude", "agent_status": "idle"],
        ]))!
        #expect(snap.agent("w1:p1")?.stateChangeSeq == 7 && snap.agent("w1:p1")?.completionSeq == 7)
        #expect(snap.agent("w1:p2")?.stateChangeSeq == 9 && snap.agent("w1:p2")?.completionSeq == nil)
        #expect(snap.agent("w1:p3")?.stateChangeSeq == nil && snap.agent("w1:p3")?.completionSeq == nil)
    }

    @Test func anAgentBuiltTheOldWayHasNoSequenceNumbers() {
        let a = Agent(pane: "w1:p1", name: "n", harness: "claude", state: .idle, workspaceID: "w1", tabID: "t", sessionID: nil, cwd: "/x")
        #expect(a.stateChangeSeq == nil && a.completionSeq == nil)
    }
}

@Suite("FakeHerdrOutage") @BlockingTests struct FakeHerdrOutageTests {
    private func agents(_ endpoint: HerdrEndpoint) throws -> [String: Agent] {
        Dictionary(uniqueKeysWithValues: try HerdrClient(endpoint: endpoint).snapshot().agents.map { ($0.pane, $0) })
    }

    @Test func theStateChangeCounterMovesAcrossPanesAndEachPaneKeepsItsOwnNumber() throws {
        let (server, endpoint) = try makeServer(agents: 4)
        defer { server.stop() }
        let ids = try agents(endpoint).keys.sorted()
        let initial = try agents(endpoint)
        #expect(initial.values.allSatisfy { $0.stateChangeSeq != nil })
        fake(endpoint, "fake.set_state", ["pane_id": ids[0], "state": "blocked"])
        fake(endpoint, "fake.set_state", ["pane_id": ids[1], "state": "blocked"])
        let after = try agents(endpoint)
        let top = initial.values.compactMap(\.stateChangeSeq).max()!
        #expect(after[ids[0]]!.stateChangeSeq! > top && after[ids[1]]!.stateChangeSeq! > after[ids[0]]!.stateChangeSeq!)
        // A pane that did not change keeps the number it had.
        #expect(after[ids[2]]!.stateChangeSeq == initial[ids[2]]!.stateChangeSeq)
        // The same state again is no change and takes no number.
        fake(endpoint, "fake.set_state", ["pane_id": ids[1], "state": "blocked"])
        #expect(try agents(endpoint)[ids[1]]!.stateChangeSeq == after[ids[1]]!.stateChangeSeq)
    }

    @Test func aFinishNumberIsSetWhenWorkCompletedAndClearedWhenItWorksOrIsBlockedAgain() throws {
        let (server, endpoint) = try makeServer(agents: 2)
        defer { server.stop() }
        let id = try agents(endpoint).keys.sorted()[0]
        func completion() throws -> Int? { try agents(endpoint)[id]!.completionSeq }
        fake(endpoint, "fake.set_state", ["pane_id": id, "state": "working"])
        #expect(try completion() == nil)
        fake(endpoint, "fake.set_state", ["pane_id": id, "state": "done"])
        let first = try completion()
        let firstChange = try agents(endpoint)[id]!.stateChangeSeq
        #expect(first != nil && first == firstChange)
        // Working again clears it, and the next finish is a new number.
        fake(endpoint, "fake.set_state", ["pane_id": id, "state": "working"])
        #expect(try completion() == nil)
        fake(endpoint, "fake.set_state", ["pane_id": id, "state": "idle"])      // working to idle completed work too
        let second = try completion()
        #expect(second != nil && second! > first!)
        fake(endpoint, "fake.set_state", ["pane_id": id, "state": "blocked"])
        #expect(try completion() == nil)
    }

    @Test func anOutageDropsTheStoreAndOnlyTheKeptAgentsAnswerAfterIt() throws {
        let dir = shortSocketDir()
        let (server, endpoint) = try makeServer(agents: 6, dir: dir)
        defer { server.stop() }
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.backoffInitial = 0.1; store.backoffMax = 0.3; store.pingInterval = 0.3
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 6 })
        let ids = store.snapshot.agents.map(\.pane)
        let kept = Array(ids.prefix(2))
        fake(endpoint, "fake.outage", ["seconds": 0.6, "keep": kept])
        #expect(waitUntil { isReconnecting(store.link) })
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 2 })
        #expect(Set(store.snapshot.agents.map(\.pane)) == Set(kept))
        // The panes are still in the session, as after a real restart; only their agents are gone.
        #expect(Set(store.snapshot.paneIDs) == Set(ids))
        // Their agents report again.
        fake(endpoint, "fake.return_panes", ["pane_ids": Array(ids[2...3])])
        #expect(waitUntil { store.snapshot.agents.count == 4 })
        fake(endpoint, "fake.return_panes")
        #expect(waitUntil { store.snapshot.agents.count == 6 })
        #expect(store.reconnectCount >= 1)
    }

    @Test func anOutageWithNoKeepListTakesEveryAgentAndTheSessionComesBackEmpty() throws {
        let (server, endpoint) = try makeServer(agents: 3)
        defer { server.stop() }
        fake(endpoint, "fake.outage", ["seconds": 0.4])
        #expect(waitUntil { (try? HerdrClient(endpoint: endpoint).snapshot()) != nil && ((try? HerdrClient(endpoint: endpoint).snapshot().agents.count) ?? -1) == 0 })
        let snap = try HerdrClient(endpoint: endpoint).snapshot()
        #expect(snap.agents.isEmpty && snap.paneIDs.count == 3)
    }
}

@Suite("StoreHeard") @BlockingTests struct StoreHeardTests {
    private func startStore(_ endpoint: HerdrEndpoint, clock: HandClock) -> HerdrStore {
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.backoffInitial = 0.1; store.backoffMax = 0.3; store.pingInterval = 0.3
        store.clock = { clock.now }
        store.start()
        return store
    }

    @Test func theFirstSnapshotStampsEveryPaneAndAnEventForOnePaneMovesThatPaneOnly() throws {
        let (server, endpoint) = try makeServer(agents: 4)
        defer { server.stop() }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = HandClock(t0)
        let store = startStore(endpoint, clock: clock)
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 4 })
        let ids = store.snapshot.agents.map(\.pane)
        #expect(ids.allSatisfy { store.heardAt($0) == t0 })
        // An agent event that names pane A and changes nothing in the snapshot (the state it already has): only A moves. The store reads a snapshot and only then
        // subscribes, so the call is repeated until the store has heard it.
        let t1 = t0.addingTimeInterval(100)
        clock.set(t1)
        let stateNow = try #require(store.snapshot.agent(ids[0])).state.rawValue
        var askedAt = Date.distantPast
        #expect(waitUntil {
            if Date().timeIntervalSince(askedAt) > 0.5 { askedAt = Date(); fake(endpoint, "fake.set_state", ["pane_id": ids[0], "state": stateNow]) }
            return store.heardAt(ids[0]) == t1
        })
        #expect(ids.dropFirst().allSatisfy { store.heardAt($0) == t0 })
    }

    @Test func anEventThatIsNotAboutTheAgentDoesNotMoveAPanesHeardTime() throws {
        let (server, endpoint) = try makeServer(agents: 3)
        defer { server.stop() }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = HandClock(t0)
        let store = startStore(endpoint, clock: clock)
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 3 })
        let ids = store.snapshot.agents.map(\.pane)
        let t1 = t0.addingTimeInterval(100)
        clock.set(t1)
        // `fake.set_harness` sends `pane.updated` for A (a pane that Herdr says something about that is not its agent: a title, a label, a move, a focus). Pane B gets an agent
        // event as the marker: events arrive in order, so once B has moved, A's event has been read. A is left where it was.
        let stateB = try #require(store.snapshot.agent(ids[1])).state.rawValue
        var askedAt = Date.distantPast
        #expect(waitUntil {
            if Date().timeIntervalSince(askedAt) > 0.5 {
                askedAt = Date()
                fake(endpoint, "fake.set_harness", ["pane_id": ids[0], "agent": "codex"])
                fake(endpoint, "fake.set_state", ["pane_id": ids[1], "state": stateB])
            }
            return store.heardAt(ids[1]) == t1
        })
        #expect(store.heardAt(ids[0]) == t0, "a pane.updated event is not news from the agent")
    }

    @Test func onlyAgentEventsNameAPane() {
        func pane(_ obj: [String: Any]) -> String? { HerdrStore.paneID(inEvent: obj) }
        // The two shapes an agent event's data can take.
        #expect(pane(["event": "pane.agent_status_changed", "data": ["pane_id": "w1:p1", "agent_status": "idle"]]) == "w1:p1")
        #expect(pane(["event": "pane.agent_detected", "data": ["pane": ["pane_id": "w2:p3"]]]) == "w2:p3")
        // An event about a pane that is not about its agent, and events that name none.
        for name in ["pane.updated", "pane.focused", "pane.moved", "pane.closed", "pane.created", "tab.focused", "workspace.updated", "layout.updated"] {
            #expect(pane(["event": name, "data": ["pane_id": "w1:p1"]]) == nil, "\(name)")
        }
        #expect(pane(["event": "pane.agent_status_changed", "data": [String: Any]()]) == nil)
        #expect(pane(["event": "pane.agent_status_changed", "data": ["pane_id": 5]]) == nil)
        #expect(pane(["event": "pane.agent_status_changed"]) == nil)
        #expect(pane(["data": ["pane_id": "w1:p1"]]) == nil)
        #expect(pane([:]) == nil)
    }

    @Test func theSnapshotBeforeALossIsKeptWhenTheLinkLeavesLiveAndSurvivesTheReconnect() throws {
        let dir = shortSocketDir()
        let (server, endpoint) = try makeServer(agents: 3, dir: dir)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = HandClock(t0)
        let store = startStore(endpoint, clock: clock)
        defer { store.stop() }
        #expect(store.lastLoss == nil, "nothing was lost before the first connection")
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 3 })
        #expect(store.lastLoss == nil, "a link that has never left live has lost nothing")
        let before = store.snapshot
        let lossAt = t0.addingTimeInterval(500)
        clock.set(lossAt)
        server.stop()
        #expect(waitUntil { isReconnecting(store.link) })
        let loss = try #require(store.lastLoss)
        #expect(loss.snapshot == before && loss.snapshot.agents.count == 3, "the loss holds what the sidebar showed")
        #expect(loss.at == lossAt, "and when the link left live")
        // The server comes back with fewer agents: the loss still holds the old ones, so the report has something to compare the fresh snapshot with.
        clock.set(lossAt.addingTimeInterval(60))
        let (server2, _) = try makeServer(agents: 2, dir: dir)
        defer { server2.stop() }
        #expect(waitUntil(20) { store.link == .live && store.snapshot.agents.count == 2 })
        #expect(store.lastLoss?.snapshot.agents.count == 3 && store.lastLoss?.at == lossAt, "the fresh snapshot never replaces it")
        let report = RestartReport.make(lastGood: store.lastLoss?.snapshot.agents ?? [], fresh: store.snapshot.agents, outageBegan: loss.at, endedAt: Date(timeIntervalSince1970: 1_800_000_560))
        #expect(report.before == 3 && report.missing.count == 1)
    }

    @Test func aStoreThatNeverReachedHerdrHasLostNothing() throws {
        let endpoint = HerdrEndpoint(session: "nolive", socketDirectory: shortSocketDir(), binaryPath: "")
        let store = startStore(endpoint, clock: HandClock(Date(timeIntervalSince1970: 1_800_000_000)))
        defer { store.stop() }
        #expect(waitUntil { isReconnecting(store.link) })
        #expect(waitUntil { store.failure?.hop == .herdrSocket })
        #expect(store.lastLoss == nil, "a launch while Herdr is down has no before, so no report")
    }

    @Test func aStateChangeMovesThatPaneAndAnUnchangedPaneKeepsItsTime() throws {
        let (server, endpoint) = try makeServer(agents: 4)
        defer { server.stop() }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = HandClock(t0)
        let store = startStore(endpoint, clock: clock)
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 4 })
        let ids = store.snapshot.agents.map(\.pane)
        let t1 = t0.addingTimeInterval(60)
        clock.set(t1)
        var askedAt = Date.distantPast
        var flip = false
        #expect(waitUntil {
            if Date().timeIntervalSince(askedAt) > 0.5 { askedAt = Date(); flip.toggle(); fake(endpoint, "fake.set_state", ["pane_id": ids[1], "state": flip ? "blocked" : "idle"]) }
            return store.heardAt(ids[1]) == t1
        })
        #expect(store.heardAt(ids[2]) == t0 && store.heardAt(ids[3]) == t0)
        // Many snapshots later (the state changes above each caused one) the quiet panes are still where they were.
        #expect(waitUntil { store.snapshot.agent(ids[1])?.stateChangeSeq != nil })
        #expect(store.heardAt(ids[2]) == t0)
    }

    @Test func theFirstSnapshotAfterAnOutageStampsEveryPaneAgain() throws {
        let dir = shortSocketDir()
        let (server, endpoint) = try makeServer(agents: 3, dir: dir)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = HandClock(t0)
        let store = startStore(endpoint, clock: clock)
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 3 })
        let ids = store.snapshot.agents.map(\.pane)
        server.stop()
        #expect(waitUntil { isReconnecting(store.link) })
        let t3 = t0.addingTimeInterval(900)
        clock.set(t3)
        let (server2, _) = try makeServer(agents: 3, dir: dir)
        defer { server2.stop() }
        #expect(waitUntil(20) { store.link == .live })
        #expect(waitUntil { ids.allSatisfy { store.heardAt($0) == t3 } })
        // The link's own clock moved too: it has been live since then.
        #expect(store.linkSince == t3)
    }

    @Test func aPaneThatIsGoneIsForgotten() throws {
        let (server, endpoint) = try makeServer(agents: 3)
        defer { server.stop() }
        let store = startStore(endpoint, clock: HandClock(Date(timeIntervalSince1970: 1_800_000_000)))
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 3 })
        let ids = store.snapshot.agents.map(\.pane)
        fake(endpoint, "fake.outage", ["seconds": 0.4, "keep": [ids[0]]])
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 1 })
        #expect(store.heardAt(ids[0]) != nil && store.heardAt(ids[1]) == nil && store.heardAt(ids[2]) == nil)
    }

    @Test func aStoppedServerFailsTheSocketHopAndAWedgedOneFailsTheSessionHop() throws {
        let dir = shortSocketDir()
        let (server, endpoint) = try makeServer(agents: 2, dir: dir)
        let client = HerdrClient(endpoint: endpoint)
        client.timeout = 0.3
        let store = HerdrStore(client: client, queue: testQueue)
        store.backoffInitial = 0.1; store.backoffMax = 0.2; store.pingInterval = 0.2
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live })
        #expect(store.failure == nil)
        // Wedged: the socket answers a connection but nothing answers a request.
        fake(endpoint, "fake.stall", ["on": true])
        #expect(waitUntil(10) { isReconnecting(store.link) && store.failure?.hop == .herdrSession })
        fake(endpoint, "fake.stall", ["on": false])
        #expect(waitUntil(10) { store.link == .live && store.failure == nil })
        // Stopped: there is no socket at all.
        server.stop()
        #expect(waitUntil(10) { isReconnecting(store.link) && store.failure?.hop == .herdrSocket })
        #expect(store.failure?.reason.hasPrefix("no socket for session") == true)
        let since = store.linkSince
        // Another failed try is not a new state: the link has been reconnecting since the first one.
        Thread.sleep(forTimeInterval: 0.5)
        #expect(store.linkSince == since)
    }
}
