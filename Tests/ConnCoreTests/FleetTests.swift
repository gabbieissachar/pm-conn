import Testing
import Foundation
import ConnCore
import FakeHerdrKit

private let mac = MachineID("mac")!, mac2 = MachineID("mac2")!, sigma = MachineID("sigma")!

private func agent(_ pane: String, _ machine: MachineID, _ state: AgentState) -> Agent {
    Agent(pane: pane, machine: machine, name: "n-\(machine)-\(pane)", harness: "claude", state: state, workspaceID: "w1", tabID: "w1:t1", sessionID: nil, cwd: "/tmp")
}
private func snap(_ agents: [Agent]) -> Snapshot { var s = Snapshot(); s.agents = agents; s.paneIDs = agents.map(\.pane); return s }
private func ask(_ ref: AgentRef, at seconds: TimeInterval) -> OpenAsk {
    OpenAsk(paneID: ref.pane, machine: ref.machine, session: "s-\(ref.pane)", message: nil, at: Date(timeIntervalSince1970: seconds))
}

private let macAgents = [agent("w1:p1", mac, .working), agent("w1:p2", mac, .idle)]
private let mac2Agents = [agent("w1:p1", mac2, .blocked), agent("w1:p2", mac2, .working)]

@Suite("The fleet's merged order (H3a)") struct FleetTests {
    private func two(live2: Bool = true) -> FleetView {
        FleetView([(mac, 0, true, snap(macAgents)), (mac2, 1, live2, snap(mac2Agents))])
    }

    @Test func oneOrderNeedsYouFirstThenWorkingTiesByMachineThenIdle() {
        // The scouts' sequence: mac2/w1:p1 blocked, mac/w1:p1 working, mac2/w1:p2 working, mac/w1:p2 idle.
        #expect(two().rows.map(\.id.description) == ["mac2/w1:p1", "mac/w1:p1", "mac2/w1:p2", "mac/w1:p2"])
    }

    @Test func theMachinesPlaceInTheListBreaksTiesNotTheOrderOfTheInput() {
        let v = FleetView([(mac2, 1, true, snap([agent("a", mac2, .working)])), (mac, 0, true, snap([agent("a", mac, .working)]))])
        #expect(v.rows.map(\.id.description) == ["mac/a", "mac2/a"])
    }

    @Test func oneMachineGivesTodaysSingleSnapshotOrder() {
        var many: [Agent] = []
        let states: [AgentState] = [.idle, .working, .done, .blocked, .working, .unknown, .idle, .blocked, .done]
        for (i, s) in states.enumerated() { many.append(agent("w\(i):p1", mac, s)) }
        let s = snap(many)
        let v = FleetView([(mac, 0, true, s)])
        #expect(v.rows == s.prioritized)
        let asks = [many[1].id: ask(many[1].id, at: 100), many[2].id: ask(many[2].id, at: 200), many[6].id: ask(many[6].id, at: 50)]
        #expect(v.rows(asks: asks) == s.prioritized(asks: asks))
        for current in [nil, many[0].id, many[3].id, many[8].id, AgentRef(machine: mac, pane: "gone")] {
            for offset in [1, -1, 3, -4] { #expect(v.agent(after: current, offset: offset, asks: asks) == s.agent(after: current, offset: offset, asks: asks)) }
            #expect(v.agent(after: current, offset: 1) == s.agent(after: current, offset: 1))
            #expect(v.nextWaiting(after: current) == s.nextWaiting(after: current))
        }
        #expect(v.needsYouCount(asks: asks) == s.agents.filter { $0.state == .blocked || asks[$0.id] != nil }.count)
    }

    @Test func aLoneMachineTakesPartEvenWhenItsLinkIsDown() {
        let v = FleetView([(mac, 0, false, snap(macAgents))])
        #expect(v.rows.count == 2 && v.isTakingPart(mac))
    }

    @Test func aDownMachineLeavesTheRowsTheShortcutsAndTheCounts() {
        let v = two(live2: false)
        #expect(v.rows.map(\.id.description) == ["mac/w1:p1", "mac/w1:p2"])
        #expect(v.needsYouCount() == 0 && v.waiting.isEmpty && v.nextWaiting(after: nil) == nil)
        #expect(!v.isTakingPart(mac2))
        // Cmd+J and the arrows never land on it.
        #expect(v.agent(after: nil, offset: 1)?.id.machine == mac && v.agent(after: AgentRef(machine: mac, pane: "w1:p2"), offset: 1)?.id.machine == mac)
        // Its last snapshot is still there for a selection that stays on it.
        #expect(v.agent(AgentRef(machine: mac2, pane: "w1:p1"))?.state == .blocked)
    }

    @Test func nextWaitingCrossesMachinesInTheOrderOfTheList() {
        let v = FleetView([(mac, 0, true, snap([agent("a", mac, .done), agent("b", mac, .working)])), (mac2, 1, true, snap([agent("a", mac2, .blocked)]))])
        #expect(v.waiting.map(\.id.description) == ["mac2/a", "mac/a"])
        #expect(v.nextWaiting(after: AgentRef(machine: mac2, pane: "a"))?.id.description == "mac/a")
        #expect(v.nextWaiting(after: AgentRef(machine: mac, pane: "a"))?.id.description == "mac2/a")
        #expect(v.nextWaiting(after: AgentRef(machine: mac, pane: "b"))?.id.description == "mac2/a")
    }

    @Test func theSamePaneIdOnTwoMachinesIsTwoAgentsInTheCountsAndTheLookups() {
        let v = two()
        #expect(v.agent(AgentRef(machine: mac, pane: "w1:p1"))?.state == .working && v.agent(AgentRef(machine: mac2, pane: "w1:p1"))?.state == .blocked)
        #expect(v.needsYouCount() == 1)
        let asks = [AgentRef(machine: mac, pane: "w1:p1"): ask(AgentRef(machine: mac, pane: "w1:p1"), at: 10)]
        #expect(v.needsYouCount(asks: asks) == 2)
        // An ask on mac/w1:p1 moves that row up but not mac2's.
        #expect(v.rows(asks: asks).map(\.id.description) == ["mac2/w1:p1", "mac/w1:p1", "mac2/w1:p2", "mac/w1:p2"])
    }

    @Test func aMachineWithNoAgentsAndNoMachinesAreFine() {
        #expect(FleetView([(mac, 0, true, .empty), (mac2, 1, true, snap(mac2Agents))]).rows.count == 2)
        #expect(FleetView.empty.rows.isEmpty && FleetView.empty.agent(after: nil, offset: 1) == nil && FleetView.empty.needsYouCount() == 0)
        #expect(FleetView.empty.agent(nil) == nil)
    }
}

@Suite("Two stand-in machines through their own stores (H3a)", .serialized) @BlockingTests struct FleetStoreTests {
    @Test func twoStoresMergeAndADownMachineLeavesWithinSeconds() throws {
        let rig = try FakeHerdrFleetRig(ids: [mac, mac2], agents: 4)
        defer { rig.stopAll() }
        // The same four pane ids on both machines.
        rig.control(mac2, "fake.set_state", ["pane_id": "w01:p1", "state": "blocked"])
        rig.control(mac, "fake.set_state", ["pane_id": "w01:p1", "state": "working"])
        rig.control(mac2, "fake.set_state", ["pane_id": "w01:p2", "state": "working"])
        rig.control(mac, "fake.set_state", ["pane_id": "w01:p2", "state": "idle"])
        for p in ["w01:p3", "w01:p4"] { rig.control(mac, "fake.set_state", ["pane_id": p, "state": "idle"]); rig.control(mac2, "fake.set_state", ["pane_id": p, "state": "idle"]) }
        let queue = testQueue
        let stores = [mac: HerdrStore(client: HerdrClient(endpoint: rig.machine(mac)!.endpoint), machine: mac, queue: queue),
                      mac2: HerdrStore(client: HerdrClient(endpoint: rig.machine(mac2)!.endpoint), machine: mac2, queue: queue)]
        for s in stores.values { s.backoffInitial = 0.1; s.backoffMax = 0.2; s.start() }
        defer { stores.values.forEach { $0.stop() } }
        func view() -> FleetView {
            FleetView([(mac, 0, stores[mac]!.link == .live, stores[mac]!.snapshot), (mac2, 1, stores[mac2]!.link == .live, stores[mac2]!.snapshot)])
        }
        #expect(waitUntil { view().takingPart.count == 2 && view().agents.count == 8 })
        #expect(view().rows.prefix(3).map(\.id.description) == ["mac2/w01:p1", "mac/w01:p1", "mac2/w01:p2"])
        #expect(view().rows.map(\.id.description).filter { $0.hasSuffix("w01:p1") } == ["mac2/w01:p1", "mac/w01:p1"])

        // A state change on one machine moves its row.
        rig.control(mac, "fake.set_state", ["pane_id": "w01:p2", "state": "blocked"])
        #expect(waitUntil { view().rows.prefix(2).map(\.id.description) == ["mac/w01:p2", "mac2/w01:p1"] })

        // Machine 2 goes away: only machine 1's rows remain, and it did not move.
        let before = view().rows.filter { $0.machine == mac }.map(\.id)
        rig.stop(mac2)
        #expect(waitUntil(20) { !view().isTakingPart(mac2) })
        #expect(view().rows.allSatisfy { $0.machine == mac } && view().rows.map(\.id) == before && view().nextWaiting(after: nil)?.machine != mac2)

        // It comes back, and all of it with it.
        try rig.restart(mac2)
        #expect(waitUntil(30) { view().isTakingPart(mac2) && view().agents.count == 8 })
    }
}
