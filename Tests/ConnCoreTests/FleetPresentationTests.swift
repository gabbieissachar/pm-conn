import Testing
import Foundation
import ConnCore

private let mac = MachineID("mac")!, mbp = MachineID("mbp")!, sigma = MachineID("sigma")!
private let utc = TimeZone(identifier: "UTC")!

private func agent(_ pane: String, _ machine: MachineID, _ state: AgentState, name: String? = nil, workspace: String = "w1") -> Agent {
    Agent(pane: pane, machine: machine, name: name ?? "n-\(machine)-\(pane)", harness: "claude", state: state, workspaceID: workspace, tabID: "\(workspace):t1", sessionID: nil, cwd: "/tmp")
}
private func snap(_ agents: [Agent], spaces: [String] = ["w1"]) -> Snapshot {
    var s = Snapshot()
    s.agents = agents; s.paneIDs = agents.map(\.pane)
    s.workspaces = spaces.enumerated().map { Workspace(id: $1, label: "space \($1)", number: $0 + 1, state: .idle, tabCount: 1, paneCount: 1) }
    return s
}
private func ask(_ ref: AgentRef, at seconds: TimeInterval) -> OpenAsk {
    OpenAsk(paneID: ref.pane, machine: ref.machine, session: "s-\(ref.pane)", message: nil, at: Date(timeIntervalSince1970: seconds))
}
private let t1405 = Date(timeIntervalSince1970: 14 * 3600 + 5 * 60)      // 14:05 UTC on 1 January 1970

private func fleet(upMbp: Bool = true, collapsed: Set<MachineID> = [], lastSeen: Date? = t1405) -> FleetPresentation {
    let view = FleetView([(mac, 0, true, snap([agent("p1", mac, .working), agent("p2", mac, .idle)])),
                          (mbp, 1, upMbp, snap([agent("p1", mbp, .blocked), agent("p2", mbp, .working)]))])
    let facts = [MachineFacts(id: mac, label: "mac", level: .up),
                 MachineFacts(id: mbp, label: "MacBook", level: upMbp ? .up : .down, reason: upMbp ? "tunnel up" : "not reachable", lastSeen: upMbp ? nil : lastSeen)]
    return FleetPresentation(view: view, facts: facts, collapsed: collapsed)
}

@Suite("The fleet in the window (H3b)") struct FleetPresentationTests {
    // MARK: one machine looks as today

    @Test func oneMachineShowsNoMachineAtAll() {
        let many = (0..<12).map { agent("p\($0)", mac, [.idle, .working, .done, .blocked][$0 % 4], workspace: "w\($0 % 3)") }
        let s = snap(many, spaces: ["w0", "w1", "w2"])
        let p = FleetPresentation(view: FleetView([(mac, 0, true, s)]), facts: [MachineFacts(id: mac, label: "mac", level: .up)])
        #expect(!p.showsChrome)
        let rows = p.agentRows()
        #expect(rows.map(\.agent) == s.prioritized)
        #expect(rows.allSatisfy { $0.chip == nil && !$0.dimmed && $0.note == nil })
        #expect(rows.map(\.shortcut) == (0..<12).map { $0 < 9 ? $0 + 1 : nil })
        #expect(p.groups(workspaces: { _ in s.workspaces }).isEmpty && p.segments.isEmpty)
        var a = many[1]
        a.name = "alpha"
        #expect(p.chip(for: a) == nil)
        #expect(p.secondLine(for: a, spaceLabel: "space w1") == "space w1")
        #expect(p.matches(a, spaceLabel: "space w1", query: "mac") == false)           // the machine is not part of what a one-machine query matches
        #expect(!p.isDown(mac))
        #expect(p.problemsNotice(["links.json entry 2 (old): the ssh alias is not allowed"]) == nil)
    }

    @Test func skippedEntriesShowOnlyWithSeveralMachines() {
        let one = FleetPresentation(view: FleetView([(mac, 0, true, snap([agent("p1", mac, .idle)]))]), facts: [MachineFacts(id: mac, label: "mac", level: .up)])
        #expect(one.problemsNotice(["a", "b"]) == nil)
        #expect(fleet().problemsNotice([]) == nil)
        #expect(fleet().problemsNotice(["a"]) == "1 skipped")
        #expect(fleet().problemsNotice(["a", "b"]) == "2 skipped")
    }

    @Test func oneMachineWhoseLinkIsDownStillShowsItsLastRowsAsToday() {
        let s = snap([agent("p1", mac, .working)])
        let p = FleetPresentation(view: FleetView([(mac, 0, false, s)]), facts: [MachineFacts(id: mac, label: "mac", level: .down, reason: "reconnecting")])
        #expect(p.agentRows().map(\.agent) == s.agents && p.agentRows().allSatisfy { !$0.dimmed && $0.shortcut != nil })
    }

    @Test func oneMachineWithAnAskOrderIsTheSnapshotsOrder() {
        let many = [agent("a", mac, .working), agent("b", mac, .idle), agent("c", mac, .blocked), agent("d", mac, .done)]
        let s = snap(many)
        let p = FleetPresentation(view: FleetView([(mac, 0, true, s)]), facts: [])
        let asks = [many[1].id: ask(many[1].id, at: 10), many[3].id: ask(many[3].id, at: 20)]
        #expect(p.agentRows(asks: asks).map(\.agent) == s.prioritized(asks: asks))
    }

    @Test func theSpacesHeaderCountsTheSpacesAndNamesTheMachinesOnlyWithSeveral() {
        let here = snap([], spaces: ["w0", "w1", "w2"]), there = snap([], spaces: ["w0", "w1"])
        let one = FleetPresentation(view: FleetView([(mac, 0, true, here)]), facts: [])
        #expect(one.spacesCount(workspaces: { one.view.snapshot(of: $0)?.workspaces ?? [] }) == "3")
        let two = FleetPresentation(view: FleetView([(mac, 0, true, here), (mbp, 1, false, there)]), facts: [])
        #expect(two.spacesCount(workspaces: { two.view.snapshot(of: $0)?.workspaces ?? [] }) == "5 \u{00b7} 2 machines")
        #expect(two.spacesCount(workspaces: { two.view.snapshot(of: $0)?.workspaces ?? [] }, noun: "sessions") == "5 \u{00b7} 2 sessions")
    }

    // MARK: two machines

    @Test func aChipOnEveryRowButTheFirstMachinesAndTheLabelIsTheText() {
        let rows = fleet().agentRows()
        #expect(rows.count == 4)
        for r in rows { #expect(r.chip == (r.agent.machine == mac ? nil : "MacBook")) }
        #expect(fleet().label(of: mbp) == "MacBook" && fleet().label(of: sigma) == "sigma")
    }

    @Test func theLiveRowsKeepTheFleetsOrderAndTheNineKeys() {
        let rows = fleet().agentRows()
        #expect(rows.map(\.agent.id.description) == ["mbp/p1", "mac/p1", "mbp/p2", "mac/p2"])
        #expect(rows.map(\.shortcut) == [1, 2, 3, 4])
        #expect(rows.allSatisfy { !$0.dimmed })
    }

    @Test func aDownMachinesRowsComeLastDimmedUnnumberedAndSayWhenItWasLastSeen() {
        let rows = fleet(upMbp: false).agentRows()
        #expect(rows.map(\.agent.id.description) == ["mac/p1", "mac/p2", "mbp/p1", "mbp/p2"])
        #expect(rows.map(\.shortcut) == [1, 2, nil, nil])
        #expect(rows.map(\.dimmed) == [false, false, true, true])
        #expect(rows[2].note == FleetPresentation.notReachable(since: t1405) && rows[2].chip == "MacBook")
        #expect(fleet(upMbp: false).isDown(mbp) && !fleet(upMbp: false).isDown(mac))
    }

    @Test func aDownMachineThatNeverAnsweredHasNoTime() {
        let rows = fleet(upMbp: false, lastSeen: nil).agentRows()
        #expect(rows[2].note == "not reachable")
    }

    @Test func noMoreThanNineKeysEvenAcrossMachines() {
        let a = (0..<7).map { agent("a\($0)", mac, .working) }, b = (0..<7).map { agent("b\($0)", mbp, .working) }
        let p = FleetPresentation(view: FleetView([(mac, 0, true, snap(a)), (mbp, 1, true, snap(b))]), facts: [])
        let rows = p.agentRows()
        #expect(rows.count == 14 && rows.compactMap(\.shortcut) == Array(1...9))
    }

    @Test func aMachineWithNoAgentsAddsNoRowButKeepsItsGroup() {
        let view = FleetView([(mac, 0, true, snap([agent("p1", mac, .idle)])), (mbp, 1, true, snap([], spaces: []))])
        let p = FleetPresentation(view: view, facts: [])
        #expect(p.agentRows().count == 1)
        #expect(p.groups(workspaces: { id in view.snapshot(of: id)?.workspaces ?? [] }).map(\.id) == [mac, mbp])
    }

    @Test func theAsksOrderAcrossMachinesAndADownMachinesAskDoesNotLeadTheList() {
        let p = fleet(upMbp: false)
        let a = p.view.agent(AgentRef(machine: mbp, pane: "p2"))!
        let rows = p.agentRows(asks: [a.id: ask(a.id, at: 99)])
        #expect(rows.first?.agent.machine == mac && rows.last?.dimmed == true)
    }

    // MARK: groups

    @Test func oneGroupPerMachineFirstMachineFirstWithTheFoldAndTheDownNote() {
        let p = fleet(upMbp: false, collapsed: [mbp])
        let g = p.groups(workspaces: { id in p.view.snapshot(of: id)?.workspaces ?? [] })
        #expect(g.map(\.id) == [mac, mbp] && g.map(\.collapsed) == [false, true] && g.map(\.dimmed) == [false, true])
        #expect(g[1].note == FleetPresentation.since(t1405) && g[0].note == nil && g[1].level == .down)
        #expect(g[0].workspaces.map(\.id) == ["w1"])
    }

    @Test func aFoldedIdOfAMachineThatIsGoneIsIgnored() {
        let p = fleet(collapsed: [sigma])
        #expect(p.groups(workspaces: { _ in [] }).allSatisfy { !$0.collapsed })
    }

    // MARK: status

    @Test func oneSegmentPerMachineAndTheWorstIsMarkedOnce() {
        #expect(fleet().segments.map(\.level) == [.up, .up] && fleet().segments.map(\.worst) == [false, false])
        let down = fleet(upMbp: false)
        #expect(down.segments.map(\.label) == ["mac", "MacBook"] && down.segments.map(\.level) == [.up, .down] && down.segments.map(\.worst) == [false, true])
    }

    @Test func twoMachinesAtTheSameWorstLevelMarkTheFirstOnly() {
        let view = FleetView([(mac, 0, true, snap([])), (mbp, 1, false, snap([])), (sigma, 2, false, snap([]))])
        let p = FleetPresentation(view: view, facts: [MachineFacts(id: mac, label: "mac", level: .up), MachineFacts(id: mbp, label: "mbp", level: .down), MachineFacts(id: sigma, label: "sigma", level: .down)])
        #expect(p.segments.map(\.worst) == [false, true, false])
    }

    @Test func connectingIsWorseThanUpAndBetterThanDown() {
        #expect(MachineLevel.up < .connecting && MachineLevel.connecting < .down)
    }

    // MARK: the switcher

    @Test func theSwitcherMatchesTheMachineWhenThereAreTwoAndTheLineNamesIt() {
        let p = fleet()
        let a = p.view.agent(AgentRef(machine: mbp, pane: "p1"))!, b = p.view.agent(AgentRef(machine: mac, pane: "p1"))!
        #expect(p.matches(a, spaceLabel: "x", query: "mbp") && p.matches(a, spaceLabel: "x", query: "macbook"))
        #expect(!p.matches(b, spaceLabel: "x", query: "mbp"))
        #expect(p.matches(b, spaceLabel: "x", query: "") && p.matches(b, spaceLabel: "x", query: "n-mac"))
        #expect(p.secondLine(for: a, spaceLabel: "build") == "build \u{00b7} MacBook" && p.secondLine(for: b, spaceLabel: "build") == "build")
        #expect(p.secondLine(for: a, spaceLabel: "") == "MacBook")
    }

    @Test func whyAMachineCannotOpen() {
        #expect(fleet(upMbp: false).whyCannotOpen(mbp, timeZone: utc) == "MacBook is not reachable since 14:05")
        #expect(fleet(upMbp: false, lastSeen: nil).whyCannotOpen(mbp, timeZone: utc) == "MacBook is not reachable")
    }

    @Test func aMachineThatIsStillConnectingSaysSoAndNotNotReachable() {
        let view = FleetView([(mac, 0, true, snap([agent("p1", mac, .idle)])), (mbp, 1, false, snap([agent("p1", mbp, .working)]))])
        let p = FleetPresentation(view: view, facts: [MachineFacts(id: mac, label: "mac", level: .up), MachineFacts(id: mbp, label: "MacBook", level: .connecting, reason: "connecting")])
        #expect(p.agentRows().last?.note == "connecting" && p.whyCannotOpen(mbp) == "MacBook is still connecting")
        #expect(p.segments.map(\.level) == [.up, .connecting] && p.segments.map(\.worst) == [false, true])
    }

    @Test func theClockIsTwentyFourHourInTheGivenZone() {
        #expect(FleetPresentation.since(t1405, timeZone: utc) == "since 14:05")
        #expect(FleetPresentation.since(t1405, timeZone: TimeZone(secondsFromGMT: 3600)!) == "since 15:05")
        #expect(FleetPresentation.since(nil) == nil)
    }
}

@Suite("The folded machines are kept as ids (H3b)") struct MachineFoldsTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "conn-test-machine-folds-\(UUID().uuidString)")! }

    @Test func savesAndLoadsIdsOnly() {
        let d = defaults()
        MachineFolds.save([mbp, sigma], to: d)
        #expect(d.array(forKey: MachineFolds.defaultsKey) as? [String] == ["mbp", "sigma"])
        #expect(MachineFolds.load(from: d) == [mbp, sigma])
    }

    @Test func anEmptySetRemovesTheKey() {
        let d = defaults()
        MachineFolds.save([mbp], to: d); MachineFolds.save([], to: d)
        #expect(d.object(forKey: MachineFolds.defaultsKey) == nil && MachineFolds.load(from: d).isEmpty)
    }

    @Test func aHandEditedValueIsCleanedNotTrusted() {
        let d = defaults()
        d.set(["mbp", "MBP", "mbp", 7, "has space", "../x", "sigma"] as [Any], forKey: MachineFolds.defaultsKey)
        #expect(MachineFolds.load(from: d) == [mbp, sigma])
        d.set("mbp", forKey: MachineFolds.defaultsKey)
        #expect(MachineFolds.load(from: d).isEmpty)
    }

    @Test func noMoreThanTheLimitIsKept() {
        let ids = (0..<40).compactMap { MachineID("m\($0)") }
        #expect(MachineFolds.clean(ids.map(\.rawValue)).count == MachineFolds.limit)
    }
}
