// The made-up conversations of slice C2 (the header: picker, star, count line, jumps): one of 40 turns whose turns are begun by you, Firstmate,
// another session and wake-ups, with two open asks and a wake-up that asks and is folded; and four more that only fill the picker (a second one with the
// same label, a closed pane, a live pane with open asks, a starred one). Every word is invented. A slice adds its own conversations in a file like this one.
import Foundation

extension FakeReaderData {
    public static let navigationSession = "00000000-0000-4000-8000-0000000000c2"
    public static let navigationTwin = "00000000-0000-4000-8000-0000000000c8"
    public static let navigationClosed = "00000000-0000-4000-8000-0000000000c9"
    public static let navigationLive = "00000000-0000-4000-8000-0000000000ca"
    public static let navigationStarred = "00000000-0000-4000-8000-0000000000cb"
    /// A conversation whose pane closed: the reader keeps its last label, `{label, live: false}`, so the index still names a pane.
    public static let navigationGone = "00000000-0000-4000-8000-0000000000cc"
    /// The pane labels of the picker's conversations: the first is shared by two (the twins).
    public static let navigationLabel = "fm-navigation", navigationLiveLabel = "worker-alpha", navigationStarredLabel = "worker-beta", navigationGoneLabel = "worker-gamma"

    /// Turn `n` of the navigation conversation is begun by you when `n % 4 == 0`, by Firstmate when `n % 4 == 1`, by another session when `n % 4 == 2` and
    /// `n % 8 == 2`, and is a wake-up in every other case. A wake-up is folded. Turns 9 and 21 (Firstmate) ask something that is still open; turn 15 (a wake-up)
    /// asks too, and is folded, so a jump to the next ask skips it and the count line counts it.
    public static let navigationTurns = 40
    public static let navigationAsks = [9, 21], navigationFoldedAsk = 15
    public static func navigationSource(_ n: Int) -> String {
        switch n % 4 {
        case 0: return "captain"
        case 1: return "firstmate"
        case 2: return n % 8 == 2 ? "peer" : "wake"
        default: return "wake"
        }
    }

    public static func navigationExchanges(id: String = navigationSession) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        return (0..<navigationTurns).map { n in
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: para(30 + (n % 5) * 8, "reply\(n)x"), input: "Navigation turn \(n): " + para(12 + (n % 3) * 6, "ask\(n)x"), steps: 0)
            e["source"] = navigationSource(n)
            e["label"] = navigationSource(n) == "wake" ? "Wake-up" : "You"
            e["verdict"] = "no-action"
            e["ask_state"] = nil
            if navigationAsks.contains(n) || n == navigationFoldedAsk { e["verdict"] = "needs-you"; e["ask_state"] = "open" }
            if navigationSource(n) == "wake" { e["folded"] = true }
            return e
        }
    }

    public static func navigationConversation() -> Conversation {
        Conversation(id: navigationSession, pane: navigationLabel, exchanges: navigationExchanges(), needs: navigationAsks.count + 1,
                     entryFields: ["home": "main", "where": "sample-project"])
    }

    /// For the header (slice Q4): a closed pane's conversation that was opened again, so Close is offered, with everything the origin line says.
    public static let headerReopened = "00000000-0000-4000-8000-0000000000cd"
    public static func headerReopenedConversation() -> Conversation {
        Conversation(id: headerReopened, pane: "worker-delta", exchanges: exchanges(id: headerReopened, turns: 4, seed: 46, start: 1_795_400_000),
                     entryFields: ["home": "secondmate-docs", "where": "sample-project", "reopened": true, "pane": ["label": "worker-delta", "herdr": "default", "live": false]])
    }

    /// The conversations that fill the picker, with the main one: a second conversation under the same label, a closed pane (no label), a pane that closed
    /// (a label with `live: false`), a live pane with open asks, a starred one. Newer `last` times come later in the list, so the picker's "newest first" has something to do.
    public static func navigationPickerConversations() -> [Conversation] {
        func small(_ id: String, _ pane: String, _ n: Int, start: Double, needs: Int = 0) -> Conversation {
            Conversation(id: id, pane: pane, exchanges: exchanges(id: id, turns: n, seed: UInt64(n) &+ 40, start: start), needs: needs)
        }
        return [
            navigationConversation(),
            small(navigationTwin, navigationLabel, 6, start: 1_796_100_000),
            small(navigationClosed, "", 5, start: 1_795_000_000),
            Conversation(id: navigationGone, pane: navigationGoneLabel, exchanges: exchanges(id: navigationGone, turns: 3, seed: 45, start: 1_795_300_000), paneLive: false),
            small(navigationLive, navigationLiveLabel, 12, start: 1_796_900_000, needs: 2),
            small(navigationStarred, navigationStarredLabel, 4, start: 1_795_500_000),
        ]
    }
}
