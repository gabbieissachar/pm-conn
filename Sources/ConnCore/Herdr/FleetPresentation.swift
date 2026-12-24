// How the fleet is shown in the window (multi-machine slice H3b; README "Machines"): the pure rules behind the grouped SPACES list, the machine chip and the dimmed rows of the AGENTS list,
// the status segment of each machine and the quick switcher's rows.
//
// The one rule that governs all of it: **one machine looks exactly like today.** Group headers, chips, dimmed rows and a segment per machine exist only when the fleet has two or more machines
// (Herdr does the same with its own `machine` token). With one machine every function here gives what the single-machine window always drew, and a test pins it.
//
//   - A machine that is up takes part in the shortcuts (Cmd+1 to Cmd+9, Cmd+J, Cmd+[ and Cmd+]) and the counts; `FleetView` already decides that. A machine that is not up has its agents here, at the end of the
//     list, dimmed, with no number: a shortcut never targets a pane that cannot be reached.
//   - The chip says which machine a row is on and is shown for every machine but the first (the first is this Mac, or the one machine a `--remote` copy shows).
import Foundation

/// How a machine's link is doing, as one of three words. The dot of its status segment, the dimming and the order of the worst state read it.
public enum MachineLevel: Int, Equatable, Comparable, Sendable {
    case up = 0, connecting = 1, down = 2
    public static func < (a: MachineLevel, b: MachineLevel) -> Bool { a.rawValue < b.rawValue }
}

/// What the window knows about one machine besides its agents: the words and times the app reads from the tunnel and the Herdr link.
public struct MachineFacts: Equatable, Sendable {
    public var id: MachineID
    /// The words a person knows the machine by (its label); the chip shows it.
    public var label: String
    public var level: MachineLevel
    /// The words after the machine's name in its status segment, without the sending state: `tunnel up`, `connecting`, `not reachable since 14:05`. Empty for this Mac's own session.
    public var reason: String
    /// The last time the machine answered, when it has answered and is not answering now.
    public var lastSeen: Date?
    /// The machine shows stand-in data (a fixture launch): its dot is purple, as the single-machine status bar's is.
    public var fixture: Bool
    public init(id: MachineID, label: String, level: MachineLevel, reason: String = "", lastSeen: Date? = nil, fixture: Bool = false) {
        self.id = id; self.label = label; self.level = level; self.reason = reason; self.lastSeen = lastSeen; self.fixture = fixture
    }
}

/// One row of the AGENTS list.
public struct FleetAgentRow: Equatable, Sendable {
    public var agent: Agent
    /// The machine chip's text; nil on a row of the first machine and in a fleet of one.
    public var chip: String?
    /// The machine is not up: the row is dimmed and says so.
    public var dimmed: Bool
    /// "not reachable since 14:05", for a dimmed row.
    public var note: String?
    /// The key number (1 to 9) the row answers to; nil for a row without one.
    public var shortcut: Int?
}

/// One machine's block of the SPACES list.
public struct FleetGroup: Equatable, Sendable {
    public var id: MachineID
    public var label: String
    public var level: MachineLevel
    public var collapsed: Bool
    public var dimmed: Bool
    /// "since 14:05" under the label of a machine that is down.
    public var note: String?
    public var workspaces: [Workspace]
}

/// One machine's segment of the status bar.
public struct FleetSegment: Equatable, Sendable {
    public var id: MachineID
    public var label: String
    public var level: MachineLevel
    public var reason: String
    public var fixture: Bool
    /// The segment shows the worst state of the fleet (and the fleet is not all up).
    public var worst: Bool
}

public struct FleetPresentation: Equatable, Sendable {
    public let view: FleetView
    public let facts: [MachineFacts]
    public let collapsed: Set<MachineID>

    public init(view: FleetView, facts: [MachineFacts], collapsed: Set<MachineID> = []) {
        self.view = view; self.facts = facts; self.collapsed = collapsed
    }

    /// Whether the window shows a machine at all: two or more machines in the fleet.
    public var showsChrome: Bool { view.members.count >= 2 }

    public func facts(for id: MachineID) -> MachineFacts? { facts.first { $0.id == id } }

    /// The machine's name as the chip and the lists show it: its label, else its id.
    public func label(of id: MachineID) -> String {
        let l = facts(for: id)?.label.trimmingCharacters(in: .whitespaces) ?? ""
        return l.isEmpty ? id.rawValue : l
    }

    /// The first machine of the list.
    public var firstMachine: MachineID? { view.members.first?.id }

    public func isDown(_ id: MachineID) -> Bool { showsChrome && !view.isTakingPart(id) }

    // MARK: the AGENTS list

    /// The AGENTS list: the machines that are up in the fleet's one order (`FleetView.rows(asks:)`), then, with two or more machines, the agents of each machine that is not up in the machine's
    /// own order, dimmed and unnumbered. With one machine: exactly `rows(asks:)`, numbered from 1, with no chip.
    public func agentRows(asks: [AgentRef: OpenAsk] = [:]) -> [FleetAgentRow] {
        let live = view.rows(asks: asks)
        var out: [FleetAgentRow] = live.enumerated().map { i, a in
            FleetAgentRow(agent: a, chip: chip(for: a), dimmed: false, note: nil, shortcut: i < 9 ? i + 1 : nil)
        }
        guard showsChrome else { return out }
        for m in view.members where !view.isTakingPart(m.id) {
            for a in m.snapshot.agents { out.append(FleetAgentRow(agent: a, chip: chip(for: a), dimmed: true, note: unreachableNote(m.id), shortcut: nil)) }
        }
        return out
    }

    /// The chip of an agent's row: the machine's label, on a row of any machine but the first, and only when the fleet has two or more machines.
    public func chip(for agent: Agent) -> String? {
        guard showsChrome, agent.machine != firstMachine else { return nil }
        return label(of: agent.machine)
    }

    // MARK: the SPACES list

    /// The words at the end of the SPACES header: the number of spaces, and with two or more machines the number of machines. `noun` is what they are counted as: with a session of
    /// this Mac ticked in the chooser they are sessions, not computers.
    public func spacesCount(workspaces: (MachineID) -> [Workspace], noun: String = "machines") -> String {
        let n = view.members.reduce(0) { $0 + workspaces($1.id).count }
        return showsChrome ? "\(n) \u{00b7} \(view.members.count) \(noun)" : "\(n)"
    }

    /// One group per machine, the first machine first. With one machine there are no groups (the list is drawn as it always was). A machine that is not up keeps its last spaces, dimmed.
    public func groups(workspaces: (MachineID) -> [Workspace]) -> [FleetGroup] {
        guard showsChrome else { return [] }
        return view.members.map { m in
            let down = !view.isTakingPart(m.id)
            return FleetGroup(id: m.id, label: label(of: m.id), level: facts(for: m.id)?.level ?? (down ? .down : .up), collapsed: collapsed.contains(m.id), dimmed: down,
                              note: down ? Self.since(facts(for: m.id)?.lastSeen) : nil, workspaces: workspaces(m.id))
        }
    }

    // MARK: the status bar

    /// The words of the notice for links-file entries that were skipped, or nil when there is nothing to say or the fleet has one machine (the status bar is drawn as it always was).
    public func problemsNotice(_ problems: [String]) -> String? {
        showsChrome && !problems.isEmpty ? "\(problems.count) skipped" : nil
    }

    /// One segment per machine, the first machine first. Empty with one machine (the status bar is drawn as it always was).
    public var segments: [FleetSegment] {
        guard showsChrome else { return [] }
        let worstLevel = view.members.map { facts(for: $0.id)?.level ?? .up }.max() ?? .up
        var marked = false
        return view.members.map { m in
            let level = facts(for: m.id)?.level ?? .up
            // Only the first segment at the worst level carries the mark, so two machines that are down do not both shout.
            let isWorst = worstLevel != .up && level == worstLevel && !marked
            if isWorst { marked = true }
            return FleetSegment(id: m.id, label: label(of: m.id), level: level, reason: facts(for: m.id)?.reason ?? "", fixture: facts(for: m.id)?.fixture ?? false, worst: isWorst)
        }
    }

    // MARK: the quick switcher

    /// What a query is matched against for an agent: its name, its space, its state, and, with two or more machines, the machine's id and label (typing `mbp` lists that machine).
    public func haystack(for agent: Agent, spaceLabel: String) -> [String] {
        var parts = [agent.name, spaceLabel, agent.state.label]
        if showsChrome { parts += [agent.machine.rawValue, label(of: agent.machine)] }
        return parts.map { $0.lowercased() }
    }

    /// Whether the agent matches a trimmed, lower-cased query (an empty query matches everything).
    public func matches(_ agent: Agent, spaceLabel: String, query: String) -> Bool {
        query.isEmpty || haystack(for: agent, spaceLabel: spaceLabel).contains { $0.contains(query) }
    }

    /// The line under a row of the switcher: `space · machine` for an agent of another machine, `space` for the first machine's.
    public func secondLine(for agent: Agent, spaceLabel: String) -> String {
        guard let c = chip(for: agent) else { return spaceLabel }
        return spaceLabel.isEmpty ? c : "\(spaceLabel) \u{00b7} \(c)"
    }

    // MARK: words

    /// "since 14:05" for a machine that stopped answering, nil when it never answered.
    public static func since(_ date: Date?, timeZone: TimeZone = .current) -> String? { date.map { "since \(clock($0, timeZone: timeZone))" } }

    /// "not reachable since 14:05", or "not reachable" when it never answered.
    public static func notReachable(since date: Date?, timeZone: TimeZone = .current) -> String {
        date.map { "not reachable since \(clock($0, timeZone: timeZone))" } ?? "not reachable"
    }

    /// The machines that are not up, first machine first (none with one machine).
    public var unreachable: [MachineID] { showsChrome ? view.members.map(\.id).filter { !view.isTakingPart($0) } : [] }

    /// Why an agent of a machine that is not up cannot be opened: `mbp is not reachable since 14:05`.
    public func whyCannotOpen(_ id: MachineID, timeZone: TimeZone = .current) -> String {
        "\(label(of: id)) is \(facts(for: id)?.level == .connecting ? "still connecting" : Self.notReachable(since: facts(for: id)?.lastSeen, timeZone: timeZone))"
    }

    /// The line under a dimmed row: `connecting` while the machine is still starting, else `not reachable since 14:05`.
    private func unreachableNote(_ id: MachineID) -> String {
        facts(for: id)?.level == .connecting ? "connecting" : Self.notReachable(since: facts(for: id)?.lastSeen)
    }

    /// The time of day as the window writes it: 24-hour, `14:05`.
    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

/// The machines whose group in the SPACES list is folded, kept as a list of machine ids (a preferences array of strings). Only ids are kept, never a label or an address.
public enum MachineFolds {
    public static let defaultsKey = "conn.machines.collapsed"
    /// More ids than this are never kept (the fleet has at most `Fleet.maxMachines` machines).
    public static let limit = 32

    /// The ids a save or a load keeps: valid ones, once each, in order. Anything else (an old or hand-edited value) is dropped.
    public static func clean(_ names: [String]) -> [MachineID] {
        var seen = Set<MachineID>()
        var out: [MachineID] = []
        for n in names {
            guard let id = MachineID(n), seen.insert(id).inserted else { continue }
            out.append(id)
            if out.count == limit { break }
        }
        return out
    }

    public static func load(from defaults: UserDefaults, key: String = defaultsKey) -> Set<MachineID> {
        Set(clean((defaults.array(forKey: key) ?? []).compactMap { $0 as? String }))
    }

    /// An empty set removes the key. The ids are written in a stable order.
    public static func save(_ ids: Set<MachineID>, to defaults: UserDefaults, key: String = defaultsKey) {
        let names = clean(ids.map(\.rawValue).sorted())
        if names.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(names.map(\.rawValue), forKey: key) }
    }
}
