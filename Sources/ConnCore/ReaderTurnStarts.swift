import Foundation

// Who began the turn a session just finished, from the reader's glance feed (`out/glance.json`, README "The glance feed": `conversations[].wake_at` and `message_at`).
//
// A hidden Watch column counts the turns that end while it is hidden as replies waiting (`WatchAttention`). A turn that a watcher alert, a background task's notice or another
// wake-up began is not a reply to anyone: the session answers a notice, usually with "nothing to do", and the person has nothing to review. The reader already tells the two apart
// for every exchange of a conversation (its `source`: "wake" for an alert or wake-up; a person's, Firstmate's or another session's message otherwise) and writes, for each conversation,
// when the newest exchange of each kind began. Conn reads that file as it reads the chains and the panes: no HTTP, no token.
//
// The feed is built after the turn began, so a run of work is told by what began since it started: a message since means a person (or Firstmate, or another session) asked for it and its
// end is a reply; only alerts since means the run answered an alert; nothing since means the feed has not caught up with the run yet (it is rebuilt a moment after a log changes), and the
// caller waits a little for it rather than guess.

/// What began the run of work a session has just finished.
public enum TurnStart: Equatable, Sendable {
    /// A message began an exchange in this run (it may have been joined by an alert): a reply waits for the person.
    case message
    /// Only alerts or wake-ups began exchanges in this run: the session answered a notice.
    case alert
    /// The feed lists the conversation and says when its exchanges began, but none began in this run: it has not caught up with the run.
    case behind
    /// The feed says nothing of this session (it is not listed, the reader is older and writes no start times, there is no file): nothing is known, so the run is a reply, as it was before the feed told.
    case unknown
}

public struct ReaderTurnStarts: Equatable, Sendable {
    /// How long before a run was seen starting an exchange of it may have begun: Herdr notices a session working a moment after its message is written to the log, and Conn notices
    /// Herdr's state a moment after that.
    public static let slack: TimeInterval = 10

    public struct Record: Equatable, Sendable {
        public var ids: [String]
        /// When the newest exchange an alert or wake-up began began (seconds since 1970); nil for none.
        public var wake: Double?
        /// When the newest exchange a message began began; nil for none.
        public var message: Double?
        public init(ids: [String], wake: Double?, message: Double?) { self.ids = ids; self.wake = wake; self.message = message }
    }

    public private(set) var records: [Record] = []
    private var chains = ReaderChains()

    public init() {}

    public init(records: [Record]) {
        self.records = records
        chains = ReaderChains(chains: records.map(\.ids).filter { $0.count > 1 })
    }

    public static func == (a: ReaderTurnStarts, b: ReaderTurnStarts) -> Bool { a.records == b.records }

    private static func seconds(_ any: Any?) -> Double? {
        guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite && d > 0 ? d : nil
    }

    /// The records in a glance feed (`{ "conversations": [ { "id": ..., "ids": [...], "wake_at": ..., "message_at": ... } ] }`). A conversation that names neither time (a reader that does not
    /// write them, or null for both) is left out: the feed says nothing of it. Anything that does not read as a feed gives none.
    public static func parse(_ data: Data) -> ReaderTurnStarts {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let convs = root["conversations"] as? [[String: Any]] else { return ReaderTurnStarts() }
        var records: [Record] = []
        for c in convs {
            let wake = seconds(c["wake_at"]), message = seconds(c["message_at"])
            guard wake != nil || message != nil else { continue }
            var ids = (c["ids"] as? [String]) ?? []
            if let id = c["id"] as? String, !ids.contains(id) { ids.append(id) }
            guard !ids.isEmpty else { continue }
            records.append(Record(ids: ids, wake: wake, message: message))
        }
        return ReaderTurnStarts(records: records)
    }

    /// The record of the conversation a session id belongs to: the id, an older id of its chain, or an address that is the first characters (at least eight) of one of them.
    public func record(for session: String) -> Record? {
        records.first { r in r.ids.contains { chains.same($0, session) } }
    }

    /// What began the run that was seen starting at `since`.
    public func start(of session: String, since: Date) -> TurnStart {
        guard let r = record(for: session) else { return .unknown }
        let from = since.timeIntervalSince1970 - Self.slack
        if let m = r.message, m >= from { return .message }
        if let w = r.wake, w >= from { return .alert }
        return .behind
    }
}
