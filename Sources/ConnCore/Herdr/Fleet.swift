// The fleet: one machine per Herdr endpoint, merged into one order (multi-machine slice H3a; README "Machines").
//
// `FleetView` is the pure part. It is built from each machine's id, its place in the list, whether it is up, and its last snapshot, and it answers the questions that mean "all machines":
// the order of the AGENTS list, the next agent after this one (Cmd+1 to Cmd+9, Cmd+J, Cmd+[ and Cmd+]), who waits on the captain, and how many need the captain.
//
//   - Only machines that are up take part. A machine that is down leaves the order and every count, and comes back with its next good snapshot.
//   - A fleet of one always takes part, up or not: a Herdr restart on a copy with one machine still shows the last snapshot, as it always has.
//   - The order is the sidebar's: needs you, then working, then done, then idle (`AgentState.listRank`); ties by the machine's place in the list, then Herdr's own order.
//     With asks the rule of `Snapshot.prioritized(asks:)` applies across machines.
//   - With one machine the result is exactly that machine's `Snapshot.prioritized(asks:)` (a test pins it).
import Foundation

public enum Fleet {
    /// The most machines Conn shows at once, this Mac included.
    public static let maxMachines = 8

    /// The id of a further session of this Mac (this Mac's first loaded session is `MachineID.local`). A pure function of the session's name: lower case, a character a machine id does
    /// not allow turned into `-`, a first character that is not a letter gets an `s` in front, at most 16 characters, and a number added when the name is taken.
    public static func localMachineID(forSession session: String, taken: Set<MachineID>) -> MachineID {
        var base = ""
        for u in session.lowercased().unicodeScalars {
            let ok = (u.value >= 0x61 && u.value <= 0x7a) || (u.value >= 0x30 && u.value <= 0x39) || u == "-"
            base.unicodeScalars.append(ok ? u : "-")
        }
        if base.isEmpty { base = "session" }
        if let f = base.unicodeScalars.first, !(f.value >= 0x61 && f.value <= 0x7a) { base = "s" + base }
        base = String(base.prefix(16))
        var candidate = base
        var n = 2
        while let id = MachineID(candidate), taken.contains(id) {
            let suffix = String(n)
            candidate = String(base.prefix(16 - suffix.count)) + suffix
            n += 1
        }
        // The loop only ends on an id that is free and valid; `base` always follows the rule, and so does base plus digits.
        return MachineID(candidate) ?? MachineID("session")!
    }
}

/// One machine as the merged view sees it.
public struct FleetMember: Equatable, Sendable {
    public var id: MachineID
    /// Its place in the machine list (this Mac is 0).
    public var order: Int
    public var live: Bool
    public var snapshot: Snapshot
    public init(id: MachineID, order: Int, live: Bool, snapshot: Snapshot) { self.id = id; self.order = order; self.live = live; self.snapshot = snapshot }
}

public struct FleetView: Equatable, Sendable {
    public let members: [FleetMember]

    public init(_ machines: [(id: MachineID, order: Int, live: Bool, snapshot: Snapshot)]) {
        members = machines.map { FleetMember(id: $0.id, order: $0.order, live: $0.live, snapshot: $0.snapshot) }.sorted { $0.order < $1.order }
    }

    public static let empty = FleetView([])

    /// The machines that take part in the order and the counts: the live ones, and a lone machine whatever its link.
    public var takingPart: [FleetMember] { members.count == 1 ? members : members.filter(\.live) }

    public func isTakingPart(_ id: MachineID) -> Bool { takingPart.contains { $0.id == id } }

    /// Every taking-part agent in the base order: machine by machine, each in Herdr's own order.
    public var agents: [Agent] { takingPart.flatMap { $0.snapshot.agents } }

    /// The agents in the order of the AGENTS list and Cmd+1 to Cmd+9: needs you, working, done, idle; ties by machine, then Herdr's order.
    public var rows: [Agent] {
        agents.enumerated().sorted { l, r in
            if l.element.state.listRank != r.element.state.listRank { return l.element.state.listRank < r.element.state.listRank }
            return l.offset < r.offset
        }.map(\.element)
    }

    /// `rows` once asks are known, by the rule of `Snapshot.prioritized(asks:)`: agents that need the captain first (prompt waiting before the rest, the newest ask first inside each group),
    /// every other agent after them in `rows`' order. `asks` is the visible set. Without asks this is exactly `rows`.
    public func rows(asks: [AgentRef: OpenAsk]) -> [Agent] {
        let base = rows
        if asks.isEmpty { return base }
        func needsYou(_ a: Agent) -> Bool { a.state == .blocked || asks[a.id] != nil }
        let front = base.enumerated().filter { needsYou($0.element) }.sorted { l, r in
            let lb = l.element.state == .blocked, rb = r.element.state == .blocked
            if lb != rb { return lb }
            let lt = asks[l.element.id]?.at ?? .distantPast, rt = asks[r.element.id]?.at ?? .distantPast
            if lt != rt { return lt > rt }
            return l.offset < r.offset
        }
        return front.map(\.element) + base.filter { !needsYou($0) }
    }

    /// The agent `offset` places after `current` in the order (wrapping at both ends). With no current agent, or one that is not in the order, it starts from the top.
    public func agent(after current: AgentRef?, offset: Int, asks: [AgentRef: OpenAsk] = [:]) -> Agent? {
        let list = rows(asks: asks)
        guard !list.isEmpty else { return nil }
        let i = list.firstIndex { $0.id == current } ?? (offset >= 0 ? -1 : 0)
        return list[((i + offset) % list.count + list.count) % list.count]
    }

    /// Agents that wait on the captain (a question or a finished task), in the order of the list.
    public var waiting: [Agent] { rows.filter { $0.state.waitsOnCaptain } }

    /// The next agent that waits on the captain after `current`, wrapping; nil if none. A machine that is down has none.
    public func nextWaiting(after current: AgentRef?) -> Agent? {
        let list = waiting
        guard !list.isEmpty else { return nil }
        guard let i = list.firstIndex(where: { $0.id == current }) else { return list[0] }
        return list[(i + 1) % list.count]
    }

    /// How many agents need the captain: prompt waiting, or an unread ask in `asks`.
    public func needsYouCount(asks: [AgentRef: OpenAsk] = [:]) -> Int { agents.filter { $0.state == .blocked || asks[$0.id] != nil }.count }

    /// The agent named by `ref` on any machine, a machine that is down included (its last snapshot): a selection stays on an agent whose machine drops.
    public func agent(_ ref: AgentRef?) -> Agent? {
        guard let ref = ref else { return nil }
        return member(ref.machine)?.snapshot.agent(ref)
    }

    public func member(_ id: MachineID) -> FleetMember? { members.first { $0.id == id } }

    public func snapshot(of id: MachineID) -> Snapshot? { member(id)?.snapshot }
}
