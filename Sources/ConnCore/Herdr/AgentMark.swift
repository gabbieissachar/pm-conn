// How old the sidebar's news about an agent is (ROADMAP L8): live, quiet or last known, in words and in a glyph of its own, never by colour alone.
//
// Herdr's events carry no time, so Conn keeps its own: `HerdrStore.heardAt` is when Conn last heard anything about the pane (an event that names it, a
// snapshot in which its state changed, or the first snapshot after the link came back). Herdr sends an event only when a state changes, so there is a second
// clock: when the agent's own session log was last written (`TranscriptClock`). This file turns those times, the agent's state and the link into a mark and
// the mark into the words a row shows. It is pure: no window, no clock of its own.
//
//   live         a row reads as it always has.
//   quiet        a `working` agent that neither clock has seen for `defaultQuietAfter` seconds (4 minutes). A hint, not an alarm: a long tool call is
//                normal. Idle, done and blocked agents are never quiet: silence is what those states look like.
//   lastKnown    the link to Herdr is not live: every row is Herdr's last word, with its age.
import Foundation

public enum AgentMark: Equatable, Sendable {
    case live
    case quiet(since: Date)
    case lastKnown(since: Date)
}

public enum AgentMarks {
    /// How long a `working` agent may say nothing before its row reads "quiet". `CONN_QUIET_AFTER_SECONDS` overrides it for checks.
    public static let defaultQuietAfter: TimeInterval = 240

    /// The mark of one agent. `heardAt` is the last time anything was heard about the pane (nil: nothing to compare, so the row is live while the link is);
    /// `writtenAt` is the last write to the agent's own session log (nil: no log was found). It can only put "quiet" off: the age counts from the later of
    /// the two, and a last-known row does not look at it.
    /// `linkSince` is when the link left live, the age a last-known row falls back to when no time was kept for the pane.
    public static func classify(state: AgentState, heardAt: Date?, writtenAt: Date? = nil, link: HerdrStore.Link, linkSince: Date? = nil, now: Date,
                                quietAfter: TimeInterval = defaultQuietAfter) -> AgentMark {
        switch link {
        case .connecting, .reconnecting:
            return .lastKnown(since: heardAt ?? linkSince ?? now)
        case .live, .fixture:
            guard state == .working, let heard = heardAt else { return .live }
            let seen = max(heard, writtenAt ?? heard)
            guard now.timeIntervalSince(seen) >= quietAfter else { return .live }
            return .quiet(since: seen)
        }
    }
}

/// Ages as a row writes them: "just now", "45 s", "4 min", "1 h 5 min", "3 d".
public enum AgeText {
    public static func short(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        if s < 5 { return "just now" }
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86_400 {
            let h = s / 3600, m = (s % 3600) / 60
            return m == 0 ? "\(h) h" : "\(h) h \(m) min"
        }
        return "\(s / 86_400) d"
    }

    /// "5 s ago", "4 min ago", and "just now" as it is.
    public static func ago(_ seconds: TimeInterval) -> String {
        let t = short(seconds)
        return t == "just now" ? t : t + " ago"
    }

    /// An outage as the strip says it: "45 s", "1 min 20 s", "2 h 5 min".
    public static func span(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        if s < 60 { return "\(s) s" }
        if s < 3600 { let m = s / 60, r = s % 60; return r == 0 ? "\(m) min" : "\(m) min \(r) s" }
        return short(TimeInterval(s))
    }
}

/// What one agent row shows for its state: which glyph, the words after the harness name, an optional line of detail, and the text a screen reader speaks.
public struct AgentRowStatus: Equatable, Sendable {
    public enum Glyph: Equatable, Sendable {
        /// The state's own symbol (blocked, done, working, idle, unknown).
        case state(AgentState)
        /// A clock: working, but nothing has been heard for a while.
        case quiet
        /// An antenna with a bar through it: Herdr is out of reach and this is its last word.
        case lastKnown
    }

    public var glyph: Glyph
    /// The words after "claude ·" on the row's second line.
    public var words: String
    /// A third, smaller line (the last known state of a row while the link is down).
    public var detail: String?
    public var accessibility: String

    public init(glyph: Glyph, words: String, detail: String? = nil, accessibility: String) {
        self.glyph = glyph; self.words = words; self.detail = detail; self.accessibility = accessibility
    }

    /// `promptShown`: the agent is at a permission prompt that Herdr did not call blocked (the overlay already made its state `blocked`). `waitsOnMacOS`: its command waits on a macOS
    /// privacy dialog (the same overlay).
    public static func make(agent: Agent, mark: AgentMark, promptShown: Bool, waitsOnMacOS: Bool = false, now: Date) -> AgentRowStatus {
        switch mark {
        case .live:
            let words = promptShown ? "permission prompt" : waitsOnMacOS ? PrivacyWords.waiting : agent.state.label
            return AgentRowStatus(glyph: .state(agent.state), words: words, accessibility: words)
        case .quiet(let since):
            let age = AgeText.short(now.timeIntervalSince(since))
            return AgentRowStatus(glyph: .quiet, words: "quiet \(age)", accessibility: "working, nothing heard for \(age)")
        case .lastKnown(let since):
            let ago = AgeText.ago(now.timeIntervalSince(since))
            let last = "last known: \(agent.state.label), \(ago)"
            return AgentRowStatus(glyph: .lastKnown, words: "reconnecting", detail: last, accessibility: "reconnecting to Herdr, \(last)")
        }
    }
}
