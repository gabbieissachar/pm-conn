// The conversations of other machines that the reader's merged list holds (README "Machines", Asks and Watch). Conn opens a conversation for an agent of another machine only
// when this list holds it for that machine: the reader's page shows it through its own link to the machine, and any other id would be a guess.
import Foundation

public struct FarSessions: Equatable, Sendable {
    /// One conversation of another machine: the machine, every session id it has had (across `/clear`), and the pane name the list gives it.
    public struct Conversation: Equatable, Sendable {
        public let machine: MachineID
        public let ids: [String]
        public let pane: String?

        public init(machine: MachineID, ids: [String], pane: String? = nil) {
            self.machine = machine
            self.ids = ids
            self.pane = pane.flatMap { $0.isEmpty ? nil : $0 }
        }

        /// Whether a session id (or its first 8 characters, as the reader's addresses allow) names this conversation.
        public func matches(_ session: String) -> Bool {
            ids.contains(session) || (session.count == 8 && ids.contains { $0.hasPrefix(session) })
        }
    }

    public let conversations: [Conversation]

    public init(_ conversations: [Conversation] = []) { self.conversations = conversations }

    /// The conversation a session id names, on whatever machine (the reader lists an id once).
    public func conversation(_ session: String) -> Conversation? { conversations.first { $0.matches(session) } }

    /// Whether the list holds this session for this machine: the same id listed for another machine is not this one's.
    public func holds(_ session: String, on machine: MachineID) -> Bool { conversations.contains { $0.machine == machine && $0.matches(session) } }
}
