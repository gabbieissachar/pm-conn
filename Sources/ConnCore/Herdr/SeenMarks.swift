// Seen state for finished agents (ROADMAP L16, decision U1=a): a Conn-local overlay, no write to Herdr and no focus call.
//
// Herdr's `done` means "finished and not yet viewed", and it clears only when a client focuses the pane, which Conn never does. So a finished agent that
// the person already opened in Conn kept counting in the Dock badge, Cmd+J and the menu bar. A pick of a `done` agent now marks that finish seen here, and
// `Snapshot.showingSeen` shows the agent as `idle` (what Herdr itself shows after a client views it), so every count that reads the app's snapshot follows.
//
// The identity of a finish is Herdr's own number for it: `completion_seq` (set when an idle transition completed work, and new for every finish), else
// `state_change_seq`, together with the Herdr session, the pane and the harness session id. A mark is dropped the moment Herdr's own snapshot shows that pane
// in another state or with another number. `blocked` is never touched: a mark can be made only on a `done` agent.
//
// Kept in the preferences like `AskReadState` (at most 200 marks, none older than 30 days) so a relaunch keeps an agent seen while Herdr still reports the
// same finish. A mark on an agent with no number at all is kept in memory only and never written.
import Foundation

public struct SeenMarks: Equatable, Sendable {
    /// Key -> when it was marked seen (seconds since 1970). Keys with a number are saved; keys without one (`#none`) are memory only.
    public private(set) var marked: [String: Double]
    public static let maxEntries = 200
    public static let maxAge: TimeInterval = 30 * 24 * 3600
    private static let sep = "\u{1F}"

    public init(marked: [String: Double] = [:]) { self.marked = marked }

    public var isEmpty: Bool { marked.isEmpty }

    /// Herdr's number for this agent's finish.
    public static func number(of a: Agent) -> Int? { a.completionSeq ?? a.stateChangeSeq }

    private static func key(_ a: Agent, herdrSession: String) -> String {
        [herdrSession, a.pane, a.sessionID ?? "", SeenMarks.number(of: a).map(String.init) ?? "none"].joined(separator: sep)
    }
    private static func prefix(_ a: Agent, herdrSession: String) -> String { [herdrSession, a.pane].joined(separator: sep) + sep }

    /// Mark this finish seen. Only a `done` agent can be marked: anything else returns false and changes nothing (`blocked` is never hidden).
    @discardableResult
    public mutating func markSeen(_ a: Agent, herdrSession: String, at date: Date = Date()) -> Bool {
        guard a.state == .done else { return false }
        marked[Self.key(a, herdrSession: herdrSession)] = date.timeIntervalSince1970
        prune(now: date)
        return true
    }

    public func isSeen(_ a: Agent, herdrSession: String) -> Bool {
        a.state == .done && marked[Self.key(a, herdrSession: herdrSession)] != nil
    }

    /// Drop the marks of this Herdr session that no longer describe what Herdr shows: the pane is gone, is not `done` any more, or finished again (another
    /// number, or another harness session). `agents` is Herdr's own list, not the one the app shows. Marks of other Herdr sessions are left alone.
    /// Returns whether anything changed.
    @discardableResult
    public mutating func observe(_ agents: [Agent], herdrSession: String) -> Bool {
        guard !marked.isEmpty else { return false }
        let mine = herdrSession + Self.sep
        var keep: [String: Double] = [:]
        for (k, t) in marked {
            guard k.hasPrefix(mine) else { keep[k] = t; continue }
            let stillDescribes = agents.contains { a in a.state == .done && k == Self.key(a, herdrSession: herdrSession) }
            if stillDescribes { keep[k] = t }
        }
        let changed = keep.count != marked.count
        marked = keep
        return changed
    }

    public mutating func clear() { marked = [:] }

    public mutating func prune(now: Date) {
        let floor = now.timeIntervalSince1970 - Self.maxAge
        marked = marked.filter { $0.value >= floor }
        if marked.count > Self.maxEntries {
            let keep = marked.sorted { $0.value > $1.value }.prefix(Self.maxEntries)
            marked = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    // MARK: preferences

    /// What goes to the preferences: the marks that carry a number.
    public var encoded: [String: Double] { marked.filter { !$0.key.hasSuffix(Self.sep + "none") } }

    /// The marks saved earlier (pruned by age and count). A value that is not a time is ignored.
    public init(decoding saved: [String: Any]?, now: Date = Date()) {
        var m: [String: Double] = [:]
        for (k, v) in saved ?? [:] { if let t = v as? Double, !k.hasSuffix(Self.sep + "none") { m[k] = t } }
        marked = m
        prune(now: now)
    }
}

extension Snapshot {
    /// This snapshot with each seen `done` agent shown as `idle`, the tab and space states rolled up the way Herdr does it. An agent in any other state is untouched.
    public func showingSeen(_ marks: SeenMarks, herdrSession: String) -> Snapshot {
        if marks.isEmpty { return self }
        var s = self
        for a in agents where a.state == .done && marks.isSeen(a, herdrSession: herdrSession) { s.setState(a.pane, to: .idle) }
        return s
    }

    /// What the app shows: Herdr's snapshot with the seen finishes cleared and then the permission prompts raised. A seen agent at a prompt reads `blocked`.
    public func shown(prompts: Set<String>, seen: SeenMarks, herdrSession: String) -> Snapshot {
        showingSeen(seen, herdrSession: herdrSession).showingPermissionPrompts(on: prompts)
    }
}
