// The made-up conversations of slice C5 (links to other sessions and to keys): one that names the others by pane label and by id, with a key that
// an earlier reply asked, and the same words in a code box and in a command; the one it names; and a third that a check lets into the list later.
// Every word is invented. A slice adds its own conversations in a file like this one and one line in `fixtureConversations`.
import Foundation

extension FakeReaderData {
    public static let linksSession = "00000000-0000-4000-8000-0000000000c5"
    public static let linksTarget = "00000000-0000-4000-8000-0000000000c6"
    public static let linksLate = "00000000-0000-4000-8000-0000000000c7"
    /// The pane labels: what a reply writes to name a conversation.
    public static let linksSourceLabel = "fm-links-source", linksTargetLabel = "leader-links-target", linksLateLabel = "fm-links-late-tab"

    /// The turn that asks the keys E1 and E2, and the turn that answers them (its `key_links` point at the first).
    public static func linksAskTurn(_ id: String = linksSession) -> String { uid(id, 2) }
    public static func linksKeyTurn(_ id: String = linksSession) -> String { uid(id, 3) }

    public static func linksExchanges(id: String = linksSession) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        func turn(_ n: Int, _ reply: String, _ fields: [String: Any] = [:]) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: "Links turn \(n)", steps: 0)
            e["verdict"] = "no-action"
            for (k, v) in fields { e[k] = v }
            return e
        }
        let long = (1...100).map { "word\($0)" }.joined(separator: " ")
        return [
            // 0: a label in prose and in a code span that is only the label, the label of a conversation the list does not have yet, and the conversation's own label.
            turn(0, "The review runs in \(linksTargetLabel), and a second worker, \(linksLateLabel), joins later. Ask `\(linksTargetLabel)` for it. This conversation is \(linksSourceLabel), so that name is no link."),
            // 1: a full session id.
            turn(1, "The log of session \(linksTarget) is the one to read."),
            // 2: asks two keyed questions that are still open.
            turn(2, "Two questions for you:\n\nE1 Which theme?\n\nE2 Which size?", ["verdict": "needs-you", "ask_state": "open"]),
            // 3: names the keys, in prose, and one that was never asked.
            turn(3, "Answer as E1=a and E2=b; E3 was not asked.", ["key_links": ["E1": uid(id, 2), "E2": uid(id, 2)]]),
            // 4: the same words where they are not links: a code box, a command, a path.
            turn(4, "Not links:\n\n```sh\nask \(linksTargetLabel)\n```\n\nThe command `\(linksTargetLabel) --force` and the path /tmp/\(linksTargetLabel)/notes."),
            // 5: a long reply that folds, with the label behind the fold.
            turn(5, long + "\n\nThe last word is \(linksTargetLabel)."),
            // 6 to 9: filler, so the conversation is taller than the window and a jump to a turn has somewhere to scroll.
            turn(6, "Filler: " + (1...150).map { "alpha\($0)" }.joined(separator: " ")),
            turn(7, "Filler: " + (1...150).map { "beta\($0)" }.joined(separator: " ")),
            turn(8, "Filler: " + (1...150).map { "gamma\($0)" }.joined(separator: " ")),
            turn(9, "Nothing to link here."),
        ]
    }

    public static func linksConversation() -> Conversation { Conversation(id: linksSession, pane: linksSourceLabel, exchanges: linksExchanges()) }
    public static func linksTargetConversation() -> Conversation { Conversation(id: linksTarget, pane: linksTargetLabel, exchanges: exchanges(id: linksTarget, turns: 8, seed: 21)) }
    public static func linksLateConversation() -> Conversation { Conversation(id: linksLate, pane: linksLateLabel, exchanges: exchanges(id: linksLate, turns: 3, seed: 22)) }
}

extension FakeReaderData {
    /// A long conversation whose replies name others the way agents do: hyphenated words that read like labels and are not (read-only, built-in), and now
    /// and then a pane label that is in the list (every 5th turn) and one that joins it later (every 50th). Replies are plain text, so a cold build of
    /// thousands of turns costs the words and not the tables.
    public static func linksLongExchanges(id: String, turns: Int) -> [[String: Any]] {
        var out = exchanges(id: id, turns: turns, seed: 31)
        for n in 0..<out.count {
            var t = "Step \(n): the read-only cache and the built-in layout were checked, see the follow-up in the dry-run notes. "
            t += (0..<40).map { "word\(($0 * 7 + n) % 97)" }.joined(separator: " ")
            if n % 5 == 0 { t += " Ask \(linksTargetLabel) about it." }
            if n % 50 == 0 { t += " The late tab is \(linksLateLabel)." }
            // Replies quote commit ids and dates in code spans: each is a word that could be the start of a session id.
            if n % 4 == 0 { t += String(format: " Commit `%08x` of `2026%04d`.", 0x4c5f_819e &+ n * 7919, n % 10000) }
            out[n]["reply"] = t
            out[n]["reply_words"] = t.split(whereSeparator: \.isWhitespace).count
            out[n]["verdict"] = "no-action"
        }
        return out
    }
}
