import Foundation

// Which conversation a live Herdr pane runs, from the reader's glance feed, for a pane Herdr itself names no session for.
//
// Herdr reports a pane's session (`agent_session`) only when its Claude hook is set up in the config folder the pane runs under. A session under a second login
// (for example `~/.claude-personal-2`, with no Herdr hook in its `settings.json`) is reported as `agent: claude` with no session, so an agent row
// stood for no conversation: the Watch view said "has no conversation in the reader" and a column's header said "no agent", although the reader had the
// conversation and knew which pane ran it. The reader says so in its glance feed (`out/glance.json`, `conversations[].pane`: the pane's name, its Herdr session and
// whether it is still live), which Conn reads as a file already (`ReaderChains`). This is that same file read for the pane.
//
// The feed names a pane by what Herdr shows (the pane's label, else its tab's), not by its pane id, and a name can repeat, so a name is believed only when exactly one
// live conversation of that Herdr session carries it. Anything else (no match, two matches, a closed pane, a feed without the Herdr session) gives nothing, which is
// what an agent with no session got before: the reader column then says so, and nothing stands in for another agent's transcript.

public struct ReaderPanes: Equatable, Sendable {
    /// One conversation a pane runs now.
    public struct Conversation: Equatable, Sendable {
        /// The newest session of the conversation (what the reader opens).
        public let id: String
        /// Every session id of the conversation, oldest first.
        public let ids: [String]
        /// The pane's name as the reader saw it, and the Herdr session the pane is in.
        public let label: String
        public let herdr: String
        /// The machine whose Herdr session the pane is in. The reader's glance feed is this Mac's, so it is the local machine.
        public let machine: MachineID
        public init(id: String, ids: [String], label: String, herdr: String, machine: MachineID = .local) {
            self.id = id; self.ids = ids; self.label = label; self.herdr = herdr; self.machine = machine
        }
    }

    /// Live conversations only: a pane that has closed names nobody.
    public private(set) var live: [Conversation] = []

    public init() {}

    public init(live: [Conversation]) { self.live = live }

    /// The panes in a glance feed (`{ "conversations": [ { "id": ..., "ids": [...], "pane": { "label": ..., "herdr": ..., "live": true } } ] }`). A record with no pane, a closed
    /// pane (`live` not true), no label, no Herdr session or an id Conn would not open is left out. Anything else gives no panes.
    public static func parse(_ data: Data) -> ReaderPanes {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let convs = root["conversations"] as? [[String: Any]] else { return ReaderPanes() }
        var live: [Conversation] = []
        for c in convs {
            guard let pane = c["pane"] as? [String: Any], (pane["live"] as? Bool) == true,
                  let label = pane["label"] as? String, !label.isEmpty,
                  let herdr = pane["herdr"] as? String, !herdr.isEmpty,
                  let id = c["id"] as? String, OpenAsk.validSession(id) else { continue }
            var ids = ((c["ids"] as? [String]) ?? []).filter(OpenAsk.validSession)
            if !ids.contains(id) { ids.append(id) }
            live.append(Conversation(id: id, ids: ids, label: label, herdr: herdr))
        }
        return ReaderPanes(live: live)
    }

    /// The conversation the live pane named `label` in Herdr session `herdr` runs: nil when none does, or when more than one does (the name then says nothing about which).
    public func conversation(label: String, herdr: String, machine: MachineID = .local) -> Conversation? {
        let hits = live.filter { $0.label == label && $0.herdr == herdr && $0.machine == machine }
        return hits.count == 1 ? hits[0] : nil
    }

    /// The session the reader opens for that pane (`conversation(label:herdr:)`'s newest id).
    public func session(label: String, herdr: String, machine: MachineID = .local) -> String? { conversation(label: label, herdr: herdr, machine: machine)?.id }

    /// The live pane that runs a conversation, found by any session id of it (a column or a star may hold an older id than the newest, or the first characters the reader writes
    /// its addresses with). nil when no live pane runs it, or when the id belongs to more than one conversation.
    public func pane(runningSession session: String) -> (label: String, herdr: String, machine: MachineID)? {
        let hits = live.filter { c in c.ids.contains { WatchLayout.same($0, session) } }
        guard hits.count == 1, let c = hits.first else { return nil }
        return (c.label, c.herdr, c.machine)
    }
}
