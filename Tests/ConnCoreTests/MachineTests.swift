import Testing
import Foundation
import ConnCore

private func agent(_ pane: String, machine: MachineID = .local, state: AgentState = .working, harness: String = "claude") -> Agent {
    Agent(pane: pane, machine: machine, name: "a-\(pane)", harness: harness, state: state, workspaceID: "w1", tabID: "w1:t1", sessionID: nil, cwd: "/tmp")
}
private let far = MachineID("mbp")!

@Suite("Machine ids and agent names") struct MachineIDTests {
    @Test func anIdFollowsTheNodesRule() {
        for ok in ["mac", "sigma", "mbp", "a", "m1", "a-b-c", "abcdefghijklmno1"] { #expect(MachineID(ok) != nil, "\(ok)") }
        // Too long (17), upper case, a leading digit or dash, a dot, a space, empty: none is an id.
        for bad in ["abcdefghijklmnop1", "Mac", "1mac", "-mac", "mac.local", "my mac", "", "mac\n"] { #expect(MachineID(bad) == nil, "\(bad)") }
    }

    @Test func theMachineFileNamesThisMac() {
        #expect(MachineID.parse(machineFile: Data(#"{"id":"studio"}"#.utf8)).rawValue == "studio")
        #expect(MachineID.parse(machineFile: Data(#"{"id":"studio","label":"Studio","extra":[1,2]}"#.utf8)).rawValue == "studio")
    }

    @Test func aMissingOrUnusableMachineFileGivesMac() {
        #expect(MachineID.parse(machineFile: nil) == .fallback)
        #expect(MachineID.parse(machineFile: Data()) == .fallback)
        #expect(MachineID.parse(machineFile: Data("not json".utf8)) == .fallback)
        #expect(MachineID.parse(machineFile: Data(#"["studio"]"#.utf8)) == .fallback)           // the wrong shape
        #expect(MachineID.parse(machineFile: Data(#"{"name":"studio"}"#.utf8)) == .fallback)     // no id
        #expect(MachineID.parse(machineFile: Data(#"{"id":7}"#.utf8)) == .fallback)
        #expect(MachineID.parse(machineFile: Data(#"{"id":"Not Valid!"}"#.utf8)) == .fallback)   // a hand-edited id that breaks the rule
        #expect(MachineID.fallback.rawValue == "mac")
    }

    @Test func thisMacIsMacUntilTheLaunchReadsAFile() {
        #expect(MachineID.local == .fallback)
    }

    @Test func anAgentRefDescribesAndRoundTrips() throws {
        let ref = AgentRef(machine: far, pane: "w1:p3")
        #expect(ref.description == "mbp/w1:p3" && "\(ref)" == "mbp/w1:p3")
        let back = try JSONDecoder().decode(AgentRef.self, from: JSONEncoder().encode(ref))
        #expect(back == ref)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(MachineID.self, from: Data(#""Bad Id""#.utf8)) }
        #expect(AgentRef.local("w1:p3").machine == .local)
    }

    @Test func twoMachinesWithOnePaneIdAreTwoAgents() {
        let a = AgentRef(machine: .local, pane: "w1:p1"), b = AgentRef(machine: far, pane: "w1:p1")
        #expect(a != b && a.hashValue != b.hashValue)
        #expect(Set([a, b]).count == 2 && [a: 1, b: 2][b] == 2)
    }

    @Test func anAgentIsNamedByItsMachineAndPane() {
        #expect(agent("w1:p1").id == AgentRef(machine: .local, pane: "w1:p1"))
        #expect(agent("w1:p1", machine: far).id == AgentRef(machine: far, pane: "w1:p1"))
        #expect(agent("w1:p1").id != agent("w1:p1", machine: far).id)
    }

    @Test func aSnapshotStampsItsMachineOnItsAgents() throws {
        let line = #"{"id":"1","result":{"type":"session_snapshot","snapshot":{"panes":[{"pane_id":"w1:p1"}],"agents":[{"pane_id":"w1:p1","agent":"claude","agent_status":"idle","workspace_id":"w1","tab_id":"w1:t1"}]}}}"#
        let root = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(try #require(Snapshot(response: root)).agents.map(\.id) == [.local("w1:p1")])
        let remote = try #require(Snapshot(response: root, machine: far))
        #expect(remote.agents.map(\.id) == [AgentRef(machine: far, pane: "w1:p1")])
        #expect(remote.agent(AgentRef(machine: far, pane: "w1:p1")) != nil && remote.agent(.local("w1:p1")) == nil)
    }
}

@Suite("Machine-qualified names in the control gate, the ledger and the asks") struct QualifiedNameTests {
    private func snapshot(_ agents: [Agent]) -> Snapshot { var s = Snapshot(); s.agents = agents; return s }

    @Test func theLedgerKeepsTwoMachinesApartThatShareAPaneId() {
        let here = agent("w1:p1"), there = agent("w1:p1", machine: far)
        var l = ControlLedger()
        let r = l.begin(.interrupt, agent: here, session: "demo", presses: [.esc], now: Date(timeIntervalSince1970: 100))
        #expect(r.agent == here.id)
        #expect(l.pending(for: here.id)?.id == r.id && l.pending(for: there.id) == nil)
        #expect(l.hasRecords(for: here.id) && !l.hasRecords(for: there.id))
        #expect(l.latest(for: there.id, now: Date(timeIntervalSince1970: 101)) == nil)
        // The far agent changing state does not resolve the local agent's control, and the local one's does.
        l.finishDelivery(r.id, .delivered, now: Date(timeIntervalSince1970: 101))
        l.observe(snapshot([agent("w1:p1", state: .working), agent("w1:p1", machine: far, state: .idle)]), now: Date(timeIntervalSince1970: 102))
        #expect(l.pending(for: here.id) != nil)
        l.observe(snapshot([agent("w1:p1", state: .idle), agent("w1:p1", machine: far, state: .working)]), now: Date(timeIntervalSince1970: 103))
        #expect(l.pending(for: here.id) == nil)
    }

    @Test func lettingGoOfOneMachineKeepsTheOtherMachinesReceipts() {
        let here = agent("w1:p1"), there = agent("w1:p1", machine: far)
        var l = ControlLedger()
        l.observe(snapshot([agent("w1:p1", state: .idle), there]), now: Date(timeIntervalSince1970: 100))
        let mine = l.begin(.interrupt, agent: here, session: "demo", presses: [.esc], now: Date(timeIntervalSince1970: 101))
        let theirs = l.begin(.interrupt, agent: there, session: "work", presses: [.esc], now: Date(timeIntervalSince1970: 101))
        l.forget(machine: .local)
        #expect(l.record(mine.id) == nil && l.pending(for: there.id)?.id == theirs.id)
        // A pane of the next session with the same id is not judged by the state the old one had.
        let next = l.begin(.interrupt, agent: here, session: "other", presses: [.esc], now: Date(timeIntervalSince1970: 102))
        l.finishDelivery(next.id, .delivered, now: Date(timeIntervalSince1970: 103))
        #expect(l.pending(for: here.id)?.id == next.id)
    }

    @Test func aWriteOnTheLocalMachineFollowsTheSessionList() {
        let on = WritePolicy(writableSessions: ["demo"])
        #expect(on.allowsWrites(to: .local("w1:p1"), session: "demo"))
        #expect(!on.allowsWrites(to: .local("w1:p1"), session: "other"))
        #expect(!WritePolicy.observeOnly.allowsWrites(to: .local("w1:p1"), session: "demo"))
    }

    @Test func anAgentOnAnotherMachineIsNeverWritableEvenWhenASessionNameMatches() {
        let on = WritePolicy(writableSessions: ["demo"])
        #expect(!on.allowsWrites(to: AgentRef(machine: far, pane: "w1:p1"), session: "demo"))
        let refused = ControlGate.check(.interrupt, agent: agent("w1:p1", machine: far), session: "demo", policy: on, pending: nil)
        #expect(refused == .failure(ControlRefusal("Sending to demo is off. Turn it on from the status bar to send keys.")))
        let local = try? ControlGate.check(.interrupt, agent: agent("w1:p1"), session: "demo", policy: on, pending: nil).get()
        #expect(local != nil)
    }

    private func ask(_ pane: String, machine: MachineID = .local, herdr: String? = "demo", message: String? = "turn-aaaa01", at: Double = 1_793_000_000) -> OpenAsk {
        OpenAsk(paneID: pane, machine: machine, herdr: herdr, session: "00000000-0000-4000-8000-000000000001", message: message, at: Date(timeIntervalSince1970: at))
    }

    @Test func aLocalAsksReadKeyKeepsTheFormSavedMarksWereMadeWith() {
        // The key the code before machine names wrote: Herdr session, pane and turn, joined with the unit separator. A mark saved then must still read.
        let saved = "demo\u{1F}w1:p3\u{1F}turn-aaaa01"
        #expect(ask("w1:p3").readKey == saved)
        let read = AskReadState(marked: [saved: 1_793_000_000])
        #expect(read.isRead(ask("w1:p3")))
        #expect(!read.isRead(ask("w1:p3", message: "turn-bbbb02")))
        // Without a Herdr name the key starts with an empty part, as it always did.
        #expect(ask("w1:p3", herdr: nil).readKey == "\u{1F}w1:p3\u{1F}turn-aaaa01")
    }

    @Test func anotherMachinesAskHasItsOwnReadKeyAndIsNotReadByALocalMark() {
        let local = ask("w1:p3"), remote = ask("w1:p3", machine: far)
        #expect(remote.readKey == "mbp\u{1F}demo\u{1F}w1:p3\u{1F}turn-aaaa01")
        #expect(remote.readKey != local.readKey)
        var read = AskReadState()
        read.markRead(local)
        #expect(read.isRead(local) && !read.isRead(remote))
    }

    @Test func asksJoinByMachineAndPane() {
        let local = ask("w1:p1"), remote = ask("w1:p1", machine: far, herdr: "demo")
        let asks = OpenAsks(feed: OpenAsksFeed(asks: [local, remote]), herdrSession: "demo")
        #expect(asks.byAgent.count == 2)
        #expect(asks.byAgent[.local("w1:p1")]?.machine == .local && asks.byAgent[AgentRef(machine: far, pane: "w1:p1")]?.machine == far)
        #expect(local.ref == .local("w1:p1") && remote.ref == AgentRef(machine: far, pane: "w1:p1"))
    }

    @Test func theAskOrderPutsEachMachinesAgentsApart() {
        let here = agent("w1:p1", state: .idle), there = agent("w1:p1", machine: far, state: .idle), third = agent("w1:p2", state: .idle)
        let s = snapshot([here, there, third])
        let asks: [AgentRef: OpenAsk] = [there.id: ask("w1:p1", machine: far, at: 1_793_000_100)]
        #expect(s.prioritized(asks: asks).map(\.id) == [there.id, here.id, third.id])
        #expect(s.agent(after: there.id, offset: 1, asks: asks)?.id == here.id)
    }

    @Test func theReaderPaneJoinHasAMachine() {
        let panes = ReaderPanes(live: [
            .init(id: "11111111-aaaa", ids: ["11111111-aaaa"], label: "worker", herdr: "demo"),
            .init(id: "22222222-bbbb", ids: ["22222222-bbbb"], label: "worker", herdr: "demo", machine: far)])
        #expect(panes.session(label: "worker", herdr: "demo") == "11111111-aaaa")
        #expect(panes.session(label: "worker", herdr: "demo", machine: far) == "22222222-bbbb")
        #expect(panes.pane(runningSession: "22222222-bbbb")?.machine == far)
    }
}
