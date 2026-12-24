// The memory line in the status bar (README "The memory line in the status bar"): under memory pressure it names the three agents that hold the most memory and says how much swap is in use.
//
// It is read-only and stops nothing. Every 5 s beat the two cheap kernel numbers are read (pressure level, swap in use) and fed to the pure machine (`MemoryLineMachine`); nothing else is touched
// while the line is not showing. Once it shows, the agents are sampled at once and then at most every 30 s, off the main thread: Herdr names each pane's shell (`pane.process_info`, read-only, at
// most 64 panes), the kernel's process table gives the tree under it, and the footprints of the processes this user may read are summed (`AgentMemory.top`). A Herdr that cannot be asked leaves the
// names out and shows the rest: no error. All the readings are injected (`Providers`), so a check feeds it a made-up pressure, a made-up table and a made-up clock.
import Foundation
import Combine
import ConnCore

@MainActor
final class MemoryLineWatch: ObservableObject {
    struct Providers {
        var level: () -> MemoryLevel = { MemoryProbe.level() }
        var swapUsed: () -> UInt64? = { MemoryProbe.swapUsed() }
        /// The agents to look at, read on the main thread at the beat: pane id and name, at most `maxPanes` of them.
        var agents: () -> [(id: String, name: String)] = { [] }
        /// A pane's shell pid, asked of Herdr (blocking: it runs off the main thread). nil: no shell, or Herdr could not be asked.
        var paneShell: @Sendable (String) -> Int32? = { _ in nil }
        var table: @Sendable () -> [ProcessEdge] = { ProcessTable.read() }
        var footprint: @Sendable (Int32) -> UInt64? = { ProcessUsage.read($0)?.footprint }
    }

    /// What the status bar shows.
    struct Line: Equatable {
        var reason: MemoryLineReason
        var text: String
        var agents: [AgentFootprint]
        var swapUsed: UInt64?
        /// When the agents were last measured (wall clock), for the tooltip; nil before the first sample ended.
        var sampledAt: Date?
    }

    static let resampleSeconds: TimeInterval = 30
    static let maxPanes = 64

    @Published private(set) var line: Line?
    var providers: Providers
    /// The clocks of a beat: a steady one (`systemUptime`) for the rules and the wall clock for the tooltip. A check replaces them with a made-up time, so two minutes pass in a moment.
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var wallClock: () -> Date = { Date() }
    private var machine = MemoryLineMachine()
    private var agents: [AgentFootprint] = []
    private var sampledAtClock: TimeInterval?
    private var sampledAtDate: Date?
    private var sampling = false
    /// Test hooks.
    private(set) var samples = 0
    private(set) var beats = 0

    init(providers: Providers = Providers()) { self.providers = providers }

    /// One beat (the 5 s stats beat). `now` is a steady clock in seconds (the machine's and the 30 s rule's), `date` the wall clock for the tooltip; both come from the clocks above unless given.
    func beat(now givenNow: TimeInterval? = nil, date givenDate: Date? = nil) async {
        let now = givenNow ?? clock(), date = givenDate ?? wallClock()
        beats += 1
        let swap = providers.swapUsed()
        guard let reason = machine.update(level: providers.level(), swapUsed: swap, now: now) else {
            if line != nil { line = nil }
            agents = []; sampledAtClock = nil; sampledAtDate = nil
            return
        }
        if !sampling, sampledAtClock.map({ now - $0 >= Self.resampleSeconds }) ?? true { await sampleAgents(now: now, date: date) }
        let next = Line(reason: reason, text: MemoryLine.text(reason: reason, swapUsed: swap, agents: agents), agents: agents, swapUsed: swap, sampledAt: sampledAtDate)
        if next != line { line = next }
    }

    private func sampleAgents(now: TimeInterval, date: Date) async {
        sampling = true
        defer { sampling = false }
        let listed = Array(providers.agents().prefix(Self.maxPanes))
        let p = providers
        let top = await Task.detached(priority: .utility) { () -> [AgentFootprint] in
            var roots: [(name: String, pid: Int32)] = []
            for a in listed { if let pid = p.paneShell(a.id) { roots.append((a.name, pid)) } }
            guard !roots.isEmpty else { return [] }
            return AgentMemory.top(3, roots: roots, table: p.table(), footprint: p.footprint)
        }.value
        samples += 1
        agents = top
        sampledAtClock = now
        sampledAtDate = date
    }

    /// The Herdr session changed: the names measured so far are of panes that are gone from the window, so the next beat measures again.
    func forgetAgents() { agents = []; sampledAtClock = nil; sampledAtDate = nil }

    /// For a check: forget everything, so the line is gone and the next pressure starts its two minutes again.
    func reset() {
        machine = MemoryLineMachine()
        agents = []; sampledAtClock = nil; sampledAtDate = nil; samples = 0; beats = 0
        line = nil
    }

    /// What the strip says. With Privacy mode on (it hides content for a shared screen) the agents' names stay out: the reason and the swap only.
    func displayText(for line: Line, privacy: Bool) -> String {
        privacy ? MemoryLine.text(reason: line.reason, swapUsed: line.swapUsed, agents: []) : line.text
    }

    /// The tooltip: what the three agents hold together and when that was measured. With Privacy mode on it says neither (the sizes would count the agents).
    func tooltip(for line: Line, privacy: Bool = false) -> String {
        if privacy { return "Conn only reads memory: it stops nothing." }
        guard !line.agents.isEmpty, let at = line.sampledAt else { return "Conn only reads memory: it stops nothing. The biggest agents are named once Herdr has said which processes each pane runs." }
        let total = line.agents.reduce(UInt64(0)) { $0 &+ $1.bytes }
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        return "These \(line.agents.count) agents hold \(MemoryLine.size(total)) together (their processes, measured at \(f.string(from: at)), at most every 30 seconds). Conn only reads memory: it stops nothing."
    }
}
