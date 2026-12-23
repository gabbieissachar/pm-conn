// Watch focus: a column's content can be hidden (blurred) so a session that is not the one being read does not pull the eye, and a hidden session whose
// running turn ends leaves a cue that stays until the column is shown again. This file is the rule, with no view in it: which sessions are hidden, whether
// each was seen working since, and the cue a finished turn raised.
//
// The cue is about a turn that ended, not a state that flickered: a session that stops working must stay stopped for `settle` seconds before the cue is raised, so
// a pause between two tool calls does not cry wolf. What the cue says follows the state the session ended in: waiting on the person ("needs you") or finished.
// Every turn that ends while the session is hidden is one reply waiting to be looked at: `pending` counts them from the moment the session was hidden, and showing the
// session (or hiding it again) starts the count over.
//
// A turn that an alert began is no reply to anyone (the owner, 2026-11-24: for a hidden column, a reply that comes in by a watcher alert or wake-up is not counted as new). The reader says
// which exchanges alerts began (`ReaderTurnStarts`); the caller passes what began the run that just ended (`startedBy`), and a run that only alerts began raises no cue and counts no reply,
// unless it ended on a question or a permission prompt (blocked): that still waits on the person. A message that began an exchange in the same run makes it a reply. When the feed has not
// caught up with the run (`behind`) the end waits up to `feedGrace` for it, then counts as it always did; a session the feed says nothing of is counted at once. A session that was already
// working when it was hidden has no known start, so its first turn counts as it always did.
//
// A turn that is still running when Conn quits is not counted (after a launch nothing is known to be running until the session is seen working, as for the cue).
//
// Hidden sessions are kept by session id (not by column), so a session keeps being hidden when its column moves with a change of count. A session whose column goes with a smaller count
// (or a loaded preset) is still hidden when the count comes back: the caller keeps the holds of every session in a column or in the last setup of any count (`keep(only:)`), and forgets
// one the person took out of its column (`forget`). Only the session ids and a pending cue are written down (`encoded`): no text from any conversation.
import Foundation

public enum WatchCue: String, Codable, Equatable, Sendable {
    /// The turn ended and nothing waits on the person.
    case finished
    /// The turn ended on a question or a permission prompt.
    case needsYou
}

public struct WatchAttention: Equatable, Sendable {
    public struct Hold: Equatable, Sendable {
        /// The session was seen working since it was hidden (or was working when it was hidden): the turn it is in is one a cue is owed for.
        public var running: Bool
        /// The turn ended while hidden: what it ended as, and when the cue was raised.
        public var cue: WatchCue?
        public var cueAt: Date?
        /// How many turns ended while hidden, since it was hidden: the replies waiting to be looked at. Nothing is kept of what they said.
        public var pending: Int = 0
        /// The session was seen starting this run of work at this time (nil: it was working already when hidden, so when it began is not known).
        public var runStart: Date?
        /// The end of the run was looked at and the feed had not caught up with it: when it was last looked at (it is looked at again until `feedGrace` has passed).
        public var deferredAt: Date?
        /// The session stopped working at this time and has not been seen working again (a cue is raised once it has stayed that way for `settle`).
        public var quietSince: Date?
        /// What it stopped as.
        public var quietState: AgentState?

        public init(running: Bool = false, cue: WatchCue? = nil, cueAt: Date? = nil, pending: Int = 0) { self.running = running; self.cue = cue; self.cueAt = cueAt; self.pending = pending }
    }

    /// How long a session must stay stopped before its turn counts as over.
    public static let settle: TimeInterval = 3
    /// How long past `settle` the end of a run waits for the reader's feed to say what began it, when the feed has not caught up with the run yet (the reader rebuilds a moment after a log changes).
    public static let feedGrace: TimeInterval = 8
    /// How often a run whose feed is behind is looked at again while it waits.
    public static let feedRecheck: TimeInterval = 1
    /// The most replies one hidden session counts (no one reads a larger number, and a settings file that says more is held to it).
    public static let maxPending = 9999

    /// The hidden sessions, by session id as the column holds it.
    public private(set) var holds: [String: Hold] = [:]

    public init() {}

    public var isEmpty: Bool { holds.isEmpty }
    public func isHidden(_ session: String) -> Bool { holds[session] != nil }
    public func cue(for session: String) -> WatchCue? { holds[session]?.cue }
    public func cueTime(for session: String) -> Date? { holds[session]?.cueAt }
    /// How many turns of a hidden session ended since it was hidden (0 for a session that is shown, or one that has not finished a turn).
    public func pending(for session: String) -> Int { holds[session]?.pending ?? 0 }

    /// Hide a session. `state` is what the app knows of it now (nil: no signal); a session that is working already owes a cue when that turn ends. Hiding one that is hidden
    /// already starts it over, count and cue included (the column's own control only hides a column that is shown).
    public mutating func hide(_ session: String, state: AgentState?) {
        holds[session] = Hold(running: state == .working)
    }

    /// Show a session again. Returns the cue it was holding (the app then lands the column on the reply that turn ended with), nil when none was.
    @discardableResult
    public mutating func show(_ session: String) -> WatchCue? {
        defer { holds.removeValue(forKey: session) }
        return holds[session]?.cue
    }

    /// Tell the rule what a hidden session is doing now. A session that is not hidden, or one with no signal (nil), changes nothing. `startedBy` says what began the run that
    /// just ended, given the session and when its run was seen starting (it is asked only when a run has stayed stopped long enough to end).
    /// Returns true when this raised a cue.
    @discardableResult
    public mutating func observe(_ session: String, state: AgentState?, now: Date, startedBy: (String, Date) -> TurnStart = { _, _ in .unknown }) -> Bool {
        guard var h = holds[session], let state = state else { return false }
        switch state {
        case .working:
            if !h.running { h.runStart = now }
            h.running = true
            h.quietSince = nil
            h.quietState = nil
            h.deferredAt = nil
        case .unknown:
            break
        case .idle, .done, .blocked:
            if h.running {
                if h.quietSince == nil { h.quietSince = now }
                h.quietState = state
            }
        }
        holds[session] = h
        return raise(session, now: now, startedBy: startedBy)
    }

    /// Raise the cues whose session has now stayed stopped long enough. Returns those sessions.
    @discardableResult
    public mutating func advance(now: Date, startedBy: (String, Date) -> TurnStart = { _, _ in .unknown }) -> [String] {
        holds.keys.sorted().filter { raise($0, now: now, startedBy: startedBy) }
    }

    /// When the next stopped session is to be looked at (nil when none is waiting): the app wakes then and calls `advance`. A session that has settled but whose run the feed has not caught up
    /// with is looked at again every `feedRecheck`, and for the last time when `feedGrace` has passed.
    public var nextSettle: Date? {
        holds.values.compactMap { h -> Date? in
            guard h.running, let since = h.quietSince else { return nil }
            guard let tried = h.deferredAt else { return since.addingTimeInterval(Self.settle) }
            return min(tried.addingTimeInterval(Self.feedRecheck), since.addingTimeInterval(Self.settle + Self.feedGrace))
        }.min()
    }

    private mutating func raise(_ session: String, now: Date, startedBy: (String, Date) -> TurnStart) -> Bool {
        guard var h = holds[session], h.running, let since = h.quietSince, let state = h.quietState, now.timeIntervalSince(since) >= Self.settle else { return false }
        let start: TurnStart = h.runStart.map { startedBy(session, $0) } ?? .unknown
        if start == .behind, now.timeIntervalSince(since) < Self.settle + Self.feedGrace {
            h.deferredAt = now
            holds[session] = h
            return false
        }
        h.deferredAt = nil
        h.runStart = nil
        h.running = false
        h.quietSince = nil
        h.quietState = nil
        if start == .alert && state != .blocked {
            holds[session] = h          // an alert's turn ended: nothing for the person to look at, so no cue and no reply
            return false
        }
        h.cue = state == .blocked ? .needsYou : .finished
        h.cueAt = now
        h.pending = min(h.pending + 1, Self.maxPending)
        holds[session] = h
        return true
    }

    /// Forget every hidden session that is not in `sessions` (one that has no column and is in no setup that can come back). Returns whether anything went.
    @discardableResult
    public mutating func keep(only sessions: Set<String>) -> Bool {
        let gone = holds.keys.filter { !sessions.contains($0) }
        for s in gone { holds.removeValue(forKey: s) }
        return !gone.isEmpty
    }

    /// Forget these sessions' holds: the person took them out of their column (closed it, or another conversation took its place), so they are no longer hidden, whatever setup they are
    /// in. Returns whether anything went.
    @discardableResult
    public mutating func forget(_ sessions: [String]) -> Bool {
        var any = false
        for s in sessions where holds.removeValue(forKey: s) != nil { any = true }
        return any
    }

    // MARK: kept across launches

    private struct Stored: Codable { var v: Int; var hidden: [String: Entry] }
    private struct Entry: Codable { var cue: WatchCue?; var at: Double?; var count: Int? }

    /// The session ids and any cue waiting, as data for Conn's own settings. Nothing is said of what any conversation holds.
    public func encoded() -> Data? {
        let hidden = holds.mapValues { Entry(cue: $0.cue, at: $0.cueAt?.timeIntervalSince1970, count: $0.cue == nil ? nil : $0.pending) }
        return try? JSONEncoder().encode(Stored(v: 1, hidden: hidden))
    }

    /// Read what `encoded` wrote. Anything that does not read as that is nothing hidden; a session id that is not one a column could hold is dropped.
    public static func decode(_ data: Data?) -> WatchAttention {
        var a = WatchAttention()
        guard let data = data, let s = try? JSONDecoder().decode(Stored.self, from: data), s.v == 1 else { return a }
        for (session, e) in s.hidden where session.count <= 200 && !session.isEmpty {
            // A reply is counted only where there is a cue; a cue written before the count was kept stands for one reply.
            let count = e.cue == nil ? 0 : max(1, min(e.count ?? 1, maxPending))
            a.holds[session] = Hold(running: false, cue: e.cue, cueAt: e.at.map { Date(timeIntervalSince1970: $0) }, pending: count)
        }
        return a
    }
}
