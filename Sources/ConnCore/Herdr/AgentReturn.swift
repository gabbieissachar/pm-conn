// Which agents came back after Herdr went away (ROADMAP L7): a restart, a sleep, a wedged server. The sidebar keeps the agents that did not come back as
// "not found" rows under a strip that counts them, and is never blank.
//
// Pure: `AgentReturn.diff` compares the agents of the last good snapshot with the first fresh one, and `RestartReport` is what the strip and the rows read.
// A real restart brings the workspaces and panes back with the same ids but an empty `agents` list until each agent reports again (a lab probe, README
// "The sidebar"), so an empty `after` is the ordinary case: everything is "not found" and returns one by one.
import Foundation

public enum AgentReturn {
    public struct Diff: Equatable, Sendable {
        /// The agents of `before` that are in `after` again.
        public var returned: [Agent]
        /// The agents of `before` that are not.
        public var notFound: [Agent]
        public init(returned: [Agent], notFound: [Agent]) { self.returned = returned; self.notFound = notFound }
    }

    /// An agent is back when its pane id is in both lists; else when its harness session id is; else when its name and folder name exactly one agent on
    /// each side (two agents with one name and folder match nothing by name: they stay "not found" rather than swap places).
    public static func diff(before: [Agent], after: [Agent]) -> Diff {
        var openBefore = before, openAfter = after
        var returned: [Agent] = []
        func take(_ matches: (Agent, Agent) -> Bool) {
            var i = 0
            while i < openBefore.count {
                if let j = openAfter.firstIndex(where: { matches(openBefore[i], $0) }) {
                    returned.append(openBefore[i]); openBefore.remove(at: i); openAfter.remove(at: j)
                } else { i += 1 }
            }
        }
        take { $0.id == $1.id }
        take { b, a in guard let x = b.sessionID, !x.isEmpty, let y = a.sessionID else { return false }; return x == y }
        // By name and folder, only where that is unambiguous on both sides among what is left.
        func key(_ a: Agent) -> String { a.name + "\u{1F}" + a.cwd }
        let beforeCount = Dictionary(openBefore.map { (key($0), 1) }, uniquingKeysWith: +)
        let afterCount = Dictionary(openAfter.map { (key($0), 1) }, uniquingKeysWith: +)
        take { b, a in key(b) == key(a) && beforeCount[key(b)] == 1 && afterCount[key(a)] == 1 }
        let order = Dictionary(before.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        returned.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        return Diff(returned: returned, notFound: openBefore)
    }
}

/// An agent that was in the last good snapshot and has not come back, with when it was last heard of.
public struct MissingAgent: Equatable, Identifiable, Sendable {
    public var agent: Agent
    public var lastSeen: Date
    public var id: String { agent.pane }
    public init(agent: Agent, lastSeen: Date) { self.agent = agent; self.lastSeen = lastSeen }
}

/// What the strip at the top of the AGENTS list says about the last outage.
public struct RestartReport: Equatable, Sendable {
    /// Agents in the last good snapshot.
    public var before: Int
    public var missing: [MissingAgent]
    public var outageSeconds: TimeInterval
    /// When Herdr answered again.
    public var endedAt: Date

    public init(before: Int, missing: [MissingAgent], outageSeconds: TimeInterval, endedAt: Date) {
        self.before = before; self.missing = missing; self.outageSeconds = outageSeconds; self.endedAt = endedAt
    }

    /// The report of one outage. `lastGood` is the snapshot taken when the link left live (a missing agent was last seen then, at `outageBegan`), `fresh` the first
    /// one after it, `carried` the previous report's agents still missing from `fresh` (an agent that was not found before and is not found now stays listed).
    public static func make(lastGood: [Agent], fresh: [Agent], outageBegan: Date, endedAt: Date, carried: [MissingAgent] = []) -> RestartReport {
        let d = AgentReturn.diff(before: lastGood, after: fresh)
        var missing = d.notFound.map { MissingAgent(agent: $0, lastSeen: outageBegan) }
        var carriedCount = 0
        for c in carried where !lastGood.contains(where: { $0.pane == c.id }) {
            if !AgentReturn.diff(before: [c.agent], after: fresh).notFound.isEmpty { missing.append(c); carriedCount += 1 }
        }
        return RestartReport(before: lastGood.count + carriedCount, missing: missing,
                             outageSeconds: max(0, endedAt.timeIntervalSince(outageBegan)), endedAt: endedAt)
    }

    /// The agents still not in the live snapshot. Computed against it, so an agent that reports again leaves the list on its own.
    public func stillMissing(in agents: [Agent]) -> [MissingAgent] {
        let gone = Set(AgentReturn.diff(before: missing.map(\.agent), after: agents).notFound.map(\.pane))
        return missing.filter { gone.contains($0.id) }
    }

    /// "Back after 1 min 20 s: 22 of 24 agents returned, 2 not found" (or "24 of 24 agents returned" when none is missing).
    public func headline(stillMissing count: Int) -> String {
        let back = max(0, before - count)
        let tail = count == 0 ? "\(back) of \(before) agents returned" : "\(back) of \(before) agents returned, \(count) not found"
        return "Back after \(AgeText.span(outageSeconds)): \(tail)"
    }
}

public enum ReturnPolicy {
    /// An outage that lost nobody is mentioned only when it lasted at least this many seconds (a blink of the link is not news).
    public static let showAfter: TimeInterval = 5
    /// And then only for this long.
    public static let allBackLingers: TimeInterval = 30

    /// The strip shows while anything is still missing (until the person clears it), and, when all came back after a real outage, for half a minute.
    public static func shows(report: RestartReport, now: Date, snapshot: [Agent]) -> Bool {
        if !report.stillMissing(in: snapshot).isEmpty { return true }
        return report.outageSeconds >= showAfter && now.timeIntervalSince(report.endedAt) < allBackLingers
    }
}
