import Testing
import Foundation
import Darwin
import ConnCore
import FakeHerdrKit

private let GB: UInt64 = 1_073_741_824

/// The memory line (README "The memory line in the status bar"): the rule for when it shows, the words it says, the process tree and the sums.
@Suite("Memory line: when it shows") struct MemoryLineMachineTests {
    private let two = MemoryLineMachine.pressureSeconds
    private let ten = MemoryLineMachine.swapSeconds
    private let thirty = MemoryLineMachine.easeSeconds

    @Test func theRuleIsTwoMinutesOfPressureOrTenMinutesOfSwapAboveSixGigabytesAndThirtyMinutesToEase() {
        #expect(MemoryLineMachine.pressureSeconds == 120 && MemoryLineMachine.swapSeconds == 600 && MemoryLineMachine.easeSeconds == 1800)
        #expect(MemoryLineMachine.swapBytes == 6 * GB)
    }

    @Test func theKernelsNumbersAreTheThreeLevelsAndAnythingElseIsNormal() {
        #expect(MemoryLevel(kernel: 1) == .normal && MemoryLevel(kernel: 2) == .warning && MemoryLevel(kernel: 4) == .critical)
        for odd in [0, 3, 5, -1, 99] { #expect(MemoryLevel(kernel: odd) == .normal, "\(odd)") }
    }

    @Test func pressureShowsTheLineOnlyAfterTwoMinutesInARow() {
        var m = MemoryLineMachine()
        #expect(m.update(level: .normal, swapUsed: 0, now: 0) == nil)
        #expect(m.update(level: .warning, swapUsed: 0, now: 10) == nil)
        #expect(m.update(level: .warning, swapUsed: 0, now: 10 + two - 0.001) == nil)
        #expect(m.update(level: .warning, swapUsed: 0, now: 10 + two) == .warning)
        #expect(m.shown)
        #expect(m.update(level: .critical, swapUsed: 0, now: 200) == .critical, "the words follow the level now")
    }

    @Test func pressureThatFlapsAroundTheTwoMinutesNeverShowsIt() {
        var m = MemoryLineMachine()
        var t = 0.0
        for _ in 0..<20 {
            for _ in 0..<5 { _ = m.update(level: .warning, swapUsed: 0, now: t); t += 20 }       // 100 seconds of warning
            _ = m.update(level: .normal, swapUsed: 0, now: t); t += 5                              // then one normal reading
        }
        #expect(!m.shown)
    }

    @Test func swapAboveSixGigabytesShowsItAfterTenMinutesAndSixExactlyIsNotHigh() {
        var m = MemoryLineMachine()
        #expect(m.update(level: .normal, swapUsed: 6 * GB, now: 0) == nil)
        #expect(m.update(level: .normal, swapUsed: 6 * GB, now: 5000) == nil, "six gigabytes is not above six")
        var s = MemoryLineMachine()
        #expect(s.update(level: .normal, swapUsed: 6 * GB + 1, now: 0) == nil)
        #expect(s.update(level: .normal, swapUsed: 7 * GB, now: ten - 1) == nil)
        #expect(s.update(level: .normal, swapUsed: 7 * GB, now: ten) == .swap)
        // Swap that drops under the line in between starts the ten minutes again.
        var f = MemoryLineMachine()
        _ = f.update(level: .normal, swapUsed: 7 * GB, now: 0)
        _ = f.update(level: .normal, swapUsed: 1 * GB, now: 300)
        #expect(f.update(level: .normal, swapUsed: 7 * GB, now: ten) == nil)
        #expect(f.update(level: .normal, swapUsed: 7 * GB, now: 300 + ten) == nil, "300 to 900 is not 600 in a row from 600")
    }

    @Test func swapThatCannotBeReadCountsAsNone() {
        var m = MemoryLineMachine()
        #expect(m.update(level: .normal, swapUsed: nil, now: 0) == nil)
        #expect(m.update(level: .normal, swapUsed: nil, now: 100_000) == nil)
    }

    @Test func onceUpItStaysWhileEitherHoldsAndForThirtyMinutesAfterBothClear() {
        var m = MemoryLineMachine()
        _ = m.update(level: .warning, swapUsed: 0, now: 0)
        #expect(m.update(level: .warning, swapUsed: 0, now: two) == .warning)
        #expect(m.update(level: .warning, swapUsed: 0, now: 5000) == .warning, "as long as it holds")
        // Pressure ends, swap is high but has not been for ten minutes: still up (it is bad, only not for long enough to start it).
        #expect(m.update(level: .normal, swapUsed: 7 * GB, now: 6000) == .swap)
        // Both clear at 7000.
        #expect(m.update(level: .normal, swapUsed: 0, now: 7000) == .eased)
        #expect(m.update(level: .normal, swapUsed: 0, now: 7000 + thirty - 1) == .eased)
        #expect(m.update(level: .normal, swapUsed: 0, now: 7000 + thirty) == nil)
        #expect(!m.shown)
    }

    @Test func aBadReadingDuringTheEasingKeepsItUpAndTheThirtyMinutesStartAgain() {
        var m = MemoryLineMachine()
        _ = m.update(level: .critical, swapUsed: 0, now: 0)
        _ = m.update(level: .critical, swapUsed: 0, now: two)
        _ = m.update(level: .normal, swapUsed: 0, now: 500)                                  // clear since 500
        #expect(m.update(level: .warning, swapUsed: 0, now: 1500) == .warning)              // a short return of pressure
        #expect(m.update(level: .normal, swapUsed: 0, now: 1600) == .eased)                // clear since 1600
        #expect(m.update(level: .normal, swapUsed: 0, now: 1600 + thirty - 1) == .eased)
        #expect(m.update(level: .normal, swapUsed: 0, now: 1600 + thirty) == nil)
    }

    @Test func afterItIsGoneItNeedsTheTwoMinutesAgain() {
        var m = MemoryLineMachine()
        _ = m.update(level: .warning, swapUsed: 0, now: 0)
        _ = m.update(level: .warning, swapUsed: 0, now: two)
        _ = m.update(level: .normal, swapUsed: 0, now: 200)
        #expect(m.update(level: .normal, swapUsed: 0, now: 200 + thirty) == nil)
        #expect(m.update(level: .warning, swapUsed: 0, now: 5000) == nil)
        #expect(m.update(level: .warning, swapUsed: 0, now: 5000 + two) == .warning)
    }
}

@Suite("Memory line: the words") struct MemoryLineTextTests {
    @Test func sizesAreInGigabytesFromAGigabyteAndInMegabytesBelow() {
        #expect(MemoryLine.size(3 * GB + GB / 10) == "3.1 GB")
        #expect(MemoryLine.size(GB) == "1.0 GB")
        #expect(MemoryLine.size(640 * 1_048_576) == "640 MB")
        #expect(MemoryLine.size(1) == "0 MB")
        #expect(MemoryLine.size(GB - 1) == "1.0 GB", "1024 MB would be a gigabyte said badly")
        #expect(MemoryLine.size(1023 * 1_048_576) == "1023 MB")
    }

    @Test func theLineNamesTheReasonTheSwapAndTheBiggestAgents() {
        let agents = [AgentFootprint(name: "alpha", bytes: 3 * GB + GB / 10), AgentFootprint(name: "beta", bytes: 2 * GB), AgentFootprint(name: "gamma", bytes: 900 * 1_048_576)]
        #expect(MemoryLine.text(reason: .warning, swapUsed: 8 * GB + GB / 3, agents: agents) == "Memory warning \u{b7} swap 8.3 GB \u{b7} biggest agents: alpha 3.1 GB, beta 2.0 GB, gamma 900 MB")
        #expect(MemoryLine.text(reason: .critical, swapUsed: 0, agents: agents).hasPrefix("Memory critical \u{b7} swap 0 MB \u{b7} "))
        #expect(MemoryLine.text(reason: .swap, swapUsed: 7 * GB, agents: []) == "Swap is high \u{b7} swap 7.0 GB")
        #expect(MemoryLine.text(reason: .eased, swapUsed: nil, agents: agents) == "Memory pressure has eased \u{b7} biggest agents: alpha 3.1 GB, beta 2.0 GB, gamma 900 MB")
        #expect(MemoryLine.text(reason: .warning, swapUsed: nil, agents: []) == "Memory warning", "Herdr unreachable and swap unreadable: the reason alone, no error")
        for reason in [MemoryLineReason.critical, .warning, .swap, .eased] { #expect(!MemoryLine.text(reason: reason, swapUsed: GB, agents: agents).contains("\u{2014}")) }
    }
}

@Suite("Memory line: the process tree and the sums") struct ProcessTreeTests {
    private func edges(_ pairs: [(Int32, Int32)]) -> [ProcessEdge] { pairs.map { ProcessEdge(pid: $0.0, ppid: $0.1) } }

    @Test func aSubtreeIsTheRootAndEverythingBelowItBreadthFirst() {
        let t = ProcessTree(edges([(10, 1), (11, 10), (12, 10), (13, 11), (14, 13), (20, 1), (21, 20)]))
        #expect(t.subtree(of: 10) == [10, 11, 12, 13, 14])
        #expect(t.subtree(of: 20) == [20, 21])
        #expect(t.subtree(of: 14) == [14])
        #expect(t.subtree(of: 999) == [999], "a root the table does not know is itself alone")
    }

    @Test func aTableThatChangedWhileItWasReadCannotHangOrRepeat() {
        // A cycle (a parent that became a child), a process that is its own parent, a pid listed twice, and a parent that is gone.
        let t = ProcessTree(edges([(10, 11), (11, 10), (12, 12), (13, 10), (13, 10), (14, 999)]))
        #expect(t.subtree(of: 10) == [10, 11, 13])
        #expect(t.subtree(of: 12) == [12])
        #expect(t.subtree(of: 14) == [14])
        #expect(t.subtree(of: 0).isEmpty && t.subtree(of: -5).isEmpty)
    }

    @Test func aRunawayTableIsCapped() {
        let chain = edges((2...6000).map { ($0, $0 - 1) })
        #expect(ProcessTree(chain).subtree(of: 1).count == 4096)
        #expect(ProcessTree(chain).subtree(of: 1, limit: 10).count == 10)
    }

    @Test func theTopAgentsAreTheBiggestTreesBiggestFirstAndTiesGoByName() {
        let table = edges([(10, 1), (11, 10), (20, 1), (21, 20), (22, 20), (30, 1), (40, 1), (41, 40), (50, 1)])
        let sizes: [Int32: UInt64] = [10: 1 * GB, 11: 2 * GB, 20: 1 * GB, 21: 1 * GB, 22: 2 * GB, 30: 3 * GB, 40: GB, 41: 2 * GB, 50: 100]
        let roots: [(name: String, pid: Int32)] = [("a", 10), ("b", 20), ("c", 30), ("d", 40), ("e", 50)]
        let top = AgentMemory.top(3, roots: roots, table: table, footprint: { sizes[$0] })
        #expect(top.map(\.name) == ["b", "a", "c"], "b = 4 GB, then a, c and d tie at 3 GB: by name")
        #expect(top.map(\.bytes) == [4 * GB, 3 * GB, 3 * GB])
        let all = AgentMemory.top(10, roots: roots, table: table, footprint: { sizes[$0] })
        #expect(all.map(\.name) == ["b", "a", "c", "d", "e"])
        #expect(AgentMemory.top(0, roots: roots, table: table, footprint: { sizes[$0] }).isEmpty)
    }

    @Test func aProcessTheKernelWillNotMeasureAddsNothingAndAnAgentWithNothingIsLeftOut() {
        let table = edges([(10, 1), (11, 10), (20, 1)])
        // The root (10) is refused, as the kernel refuses a root process; its child answers. Agent 20 has no answer at all.
        let top = AgentMemory.top(3, roots: [("alpha", 10), ("beta", 20)], table: table, footprint: { $0 == 11 ? GB : nil })
        #expect(top == [AgentFootprint(name: "alpha", bytes: GB)])
        #expect(AgentMemory.top(3, roots: [], table: table, footprint: { _ in GB }).isEmpty)
    }

    @Test func theKernelsTableFindsARealChildProcessAndItsFootprint() throws {
        // A real child of this test process (`/bin/sleep`, which this process starts and ends itself).
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }
        let me = getpid()
        let pid = child.processIdentifier
        var found = false
        _ = waitUntil(30) {
            found = ProcessTree(ProcessTable.read()).subtree(of: me).contains(pid)
            return found
        }
        #expect(found, "the child is in this process's subtree")
        #expect(ProcessUsage.read(pid)?.footprint ?? 0 > 0, "and its footprint can be read")
        let top = AgentMemory.top(3, roots: [("self", me)], table: ProcessTable.read(), footprint: { ProcessUsage.read($0)?.footprint })
        #expect(top.first?.name == "self" && (top.first?.bytes ?? 0) > 0)
    }

    @Test func theKernelsPressureAndSwapAreReadable() {
        #expect([MemoryLevel.normal, .warning, .critical].contains(MemoryProbe.level()))
        #expect(MemoryProbe.swapUsed() != nil)
    }
}

@Suite("Memory line: the pane's processes from Herdr", .serialized) struct PaneProcessTests {
    private func setPID(_ endpoint: HerdrEndpoint, _ pane: String, _ pid: Int?) throws {
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.set_pid", params: pid.map { ["pane_id": pane, "pid": $0] } ?? ["pane_id": pane])
    }

    @Test func theRequestIsReadOnlyAndGoesThroughAnObserveOnlySession() throws {
        #expect(HerdrRequest.paneProcessInfo(pane: "w01:p1").isWrite == false)
        #expect(HerdrRequest.paneProcessInfo(pane: "w01:p1").method == "pane.process_info")
        let (server, endpoint) = try makeServer(agents: 2)
        defer { server.stop() }
        try setPID(endpoint, "w01:p1", 4242)
        let client = HerdrClient(endpoint: endpoint, writePolicy: .observeOnly)
        #expect(try client.paneProcess("w01:p1") == PaneProcess(shellPID: 4242, foregroundPIDs: []))
        // The write gate still refuses a write on the same session.
        #expect(throws: HerdrError.writeRefused(session: "fake1", method: "pane.send_input")) { try client.sendInput(pane: "w01:p1", text: "x", keys: []) }
    }

    @Test func aPaneWithNoShellAnswersNullAndAnUnknownPaneIsRefused() throws {
        let (server, endpoint) = try makeServer(agents: 2)
        defer { server.stop() }
        let client = HerdrClient(endpoint: endpoint)
        #expect(try client.paneProcess("w01:p1") == PaneProcess(shellPID: nil, foregroundPIDs: []))
        try setPID(endpoint, "w01:p1", 77)
        try setPID(endpoint, "w01:p1", nil)
        #expect(try client.paneProcess("w01:p1").shellPID == nil)
        #expect(throws: HerdrError.rejected(code: "pane_not_found", message: "no such pane")) { try client.paneProcess("w99:p9") }
        #expect(throws: HerdrError.invalidArgument("pane id")) { try client.paneProcess("not a pane") }
    }
}
