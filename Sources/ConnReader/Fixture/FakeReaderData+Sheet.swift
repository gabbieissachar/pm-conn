// The made-up conversation of slice D4 (the answer sheet, README "The native reader"): five asking replies, each with its answer sheet in the `a/` object the reader writes
// for its lite page and the index's `sheets` entry. One is open and long (seven questions with notes, a dependency, a free-text question and a choice list that wraps), one is
// part answered, one is answered with a correction, one is a typed ask with gates, and one is written in two review groups. Every word is invented; no pane, person or
// project is in it. Registered in `fixtureConversations` with one line.
import Foundation

extension FakeReaderData {
    /// The session id of the "Answer sheet" conversation.
    public static let sheetSession = "00000000-0000-4000-8000-0000000000d4"
    public static let sheetStart = 1_796_000_000.0

    /// The turn's id and the time its reply was written (`exchange` writes the reply a minute after the message).
    public static func sheetTurnID(_ n: Int) -> String { uid(sheetSession, n) }
    public static func sheetReplyAt(_ n: Int) -> Double { sheetStart + Double(n) * 600 + 60 }
    /// The answer sheet id a turn's link carries: `<8 characters of the session>:<epoch>`.
    public static func sheetID(_ n: Int) -> String { "\(sheetSession.prefix(8)):\(Int(sheetReplyAt(n)))" }

    /// What the replies say: each is the markdown of its turn, with a table of the keyed calls so "Original reply" has something to draw.
    public static func sheetReply(_ n: Int) -> String {
        switch n {
        case 0:
            return "## Release plan, seven calls\n\nThe release can go out on Friday if these seven calls are made. My recommendation is in the last column.\n\n| Key | Call | Recommended |\n|---|---|---|\n| **R1** | When to ship | `now` |\n| **R2** | Who reviews | `lead` |\n| **R3** | The size of the first batch | none |\n| **R4** | Where the note goes | `both` |\n| **R5** | What to name the release | your call |\n| **R6** | Whether to keep the old export | `yes` |\n| **R7** | A longer question about the rollback plan | `staged` |\n\nReply like `R1=now; R2=lead; ...`."
        case 1: return "## Cleanup, four calls\n\nThe two calls you answered are kept below. I still need S3 and S4.\n\n| Key | Call | Recommended |\n|---|---|---|\n| S1 | Drop the cache | `drop` |\n| S2 | Keep the log | `keep` |\n| S3 | Rename the folder | `rename` |\n| S4 | Move the notes | `move` |\n\nReply like `S3=rename; S4=move`."
        case 2: return "## Naming, three calls\n\n| Key | Call | Recommended |\n|---|---|---|\n| N1 | The product name | `Harbor` |\n| N2 | The short name | `hb` |\n| N3 | The colour | `blue` |\n\nReply like `N1=Harbor; N2=hb; N3=blue`. You can correct N2 with `N2=...` after."
        case 3: return "## A call held for you in the backlog\n\nThis is a typed ask: the cards below are held in the backlog.\n\n| Key | Call | Recommended |\n|---|---|---|\n| T1 | Release the held work | `yes` |\n| T2 | Which window | `night` |\n| T3 | Notify the team | `no` |\n\nReply like `T1=yes; T2=night`."
        default: return "## Two review groups\n\n### Review group A - the layout\n\nAnswer these first.\n\n| Key | Call | Recommended |\n|---|---|---|\n| G1 | Columns | `two` |\n| G2 | Header | `small` |\n\n### Review group B - the colours\n\nThese do not depend on group A.\n\n| Key | Call | Recommended |\n|---|---|---|\n| G3 | Accent | `green` |\n| G4 | Background | `white` |\n\nReply like `G1=two; G3=green`."
        }
    }

    static func sheetCard(_ key: String, _ question: String, _ options: [(String, String, Bool)], recommended: String = "", depends: String = "none", group: Int? = nil, typed: [String: Any]? = nil) -> [String: Any] {
        var c: [String: Any] = ["key": key, "question": question, "depends": depends, "recommended": recommended,
                                "options": options.map { ["value": $0.0, "note": $0.1, "recommended": $0.2] as [String: Any] }]
        if let group { c["group"] = group }
        if let typed { c["typed"] = typed }
        return c
    }

    /// One questionnaire of the `a/` object: what `build_questionnaire` writes for the reply of turn `n`.
    static func sheetQuestionnaire(_ n: Int, title: String, cards: [[String: Any]], sent: [String: String] = [:], corrections: [String] = [], resolved: [[String: Any]] = [], locked: [[String: Any]] = [],
                                   groups: [[String: Any]] = [], extra: [String: Any] = [:]) -> [String: Any] {
        var q: [String: Any] = ["title": title, "intro": "\(title). The calls below are asked in the reply; pick one for each, or write your own.\n\n- Each card has its recommended answer starred.\n- **Fill recommended** picks them all at once.",
                                "cards": cards, "groups": groups, "resolved": resolved, "locked": locked, "corrections": corrections, "left_out": [],
                                "reply_line": "Reply with keyed answers: " + cards.compactMap { $0["key"] as? String }.map { "\($0)=..." }.joined(separator: "; "),
                                "session": sheetSession, "at": sheetReplyAt(n), "reply": sheetReply(n), "sent": sent]
        if !sent.isEmpty { q["sent_at"] = sheetReplyAt(n) + 900 }
        for (k, v) in extra { q[k] = v }
        return q
    }

    public static func sheetQuestionnaires() -> [[String: Any]] {
        let release = sheetQuestionnaire(0, title: "Release plan", cards: [
            sheetCard("R1", "When to ship the **release**", [("now", "tonight, no further review", true), ("friday", "after the Friday review", false), ("later", "", false)], recommended: "`now`, since the fixes are small"),
            sheetCard("R2", "Who reviews the change", [("lead", "the team lead reads it first", true), ("peer", "a peer reads it", false)], recommended: "the lead", depends: "R1"),
            sheetCard("R3", "The size of the first batch", [("ten", "", false), ("hundred", "", false), ("all", "", false)]),
            sheetCard("R4", "Where the note goes: the channel, the page, or both. See https://example.com/notes for the format.", [("channel", "", false), ("page", "", false), ("both", "", true), ("neither", "keep it internal", false), ("mail", "to the list", false)],
                      recommended: "both"),
            sheetCard("R5", "What to name the release", [], recommended: "your call"),
            sheetCard("R6", "Whether to keep the old export for one more release", [("yes", "", true), ("no", "", false)], recommended: "`yes`", depends: "R1, R3"),
            sheetCard("R7", "A longer question about the rollback plan, which has to say what happens to the cache, the queue and the half-finished batches if the release is stopped after the first step", [("staged", "one step at a time, with a check after each", true), ("whole", "all at once", false)],
                      recommended: "staged"),
        ])
        let part = sheetQuestionnaire(1, title: "Cleanup", cards: [
            sheetCard("S1", "Drop the cache", [("drop", "", true), ("keep", "", false)], recommended: "`drop`"),
            sheetCard("S2", "Keep the log", [("keep", "", true), ("rotate", "", false)], recommended: "`keep`"),
            sheetCard("S3", "Rename the folder", [("rename", "", true), ("leave", "", false)], recommended: "`rename`"),
            sheetCard("S4", "Move the notes", [("move", "", true), ("copy", "", false)], recommended: "`move`"),
        ], sent: ["S1": "drop", "S2": "keep"])
        let answered = sheetQuestionnaire(2, title: "Naming", cards: [
            sheetCard("N1", "The product name", [("Harbor", "", true), ("Quay", "", false)], recommended: "`Harbor`"),
            sheetCard("N2", "The short name", [("hb", "", true), ("hr", "", false)], recommended: "`hb`"),
            sheetCard("N3", "The colour", [("blue", "", true), ("teal", "", false)], recommended: "`blue`"),
        ], sent: ["N1": "Harbor", "N2": "hr", "N3": "blue"], corrections: ["N2"],
                                            resolved: [["key": "N2", "submitted": "hr", "decision": "the short name hr"]])
        let typedCard = { (key: String, question: String, options: [(String, String, Bool)], gate: [String: Any]?, chat: [String: Any]?) -> [String: Any] in
            var t: [String: Any] = ["state": "open"]
            if let gate { t["gate"] = gate }
            if let chat { t["chat"] = chat }
            return sheetCard(key, question, options, recommended: options.first { $0.2 }?.0 ?? "", typed: t)
        }
        let typed = sheetQuestionnaire(3, title: "A call held for you", cards: [
            typedCard("T1", "Release the held work", [("yes", "", true), ("no", "", false)], ["task": "ship-plan", "mode": "release", "state": "open", "reason": "waiting for your call on the plan"], nil),
            typedCard("T2", "Which window", [("night", "", true), ("day", "", false)], ["task": "ship-plan", "mode": "done", "state": "stale", "reason": ""], ["value": "night", "at": sheetReplyAt(3) + 60]),
            typedCard("T3", "Notify the team", [("no", "", true), ("yes", "", false)], nil, nil),
        ], sent: ["T2": "night"], extra: ["typed": ["sha": "5a7c91e0", "kind": "decision", "home": "main", "created_at": sheetReplyAt(3) - 30,
                                                      "writer": ["role": "leader", "session": "1a2b3c4d", "task": "ship-plan", "captain_driven": false],
                                                      "checks": ["linked": true, "unmodified": true, "writer": false], "chat": ["T2"], "lag": ["T2"],
                                                      "closed": [["key": "T4", "state": "withdrawn"]], "open": ["T1", "T3"]] as [String: Any]])
        let groups = sheetQuestionnaire(4, title: "Two review groups", cards: [
            sheetCard("G1", "Columns", [("one", "", false), ("two", "", true)], recommended: "`two`", group: 0),
            sheetCard("G2", "Header", [("small", "", true), ("none", "", false)], recommended: "`small`", group: 0),
            sheetCard("G3", "Accent", [("green", "", true), ("red", "", false)], recommended: "`green`", group: 1),
            sheetCard("G4", "Background", [("white", "", true), ("grey", "", false)], recommended: "`white`", group: 1),
        ], groups: [["label": "A", "title": "the layout", "text": "Answer these first."], ["label": "B", "title": "the colours", "text": "These do not depend on group A."]],
                                         extra: ["left_out": ["Z1"]])
        return [release, part, answered, typed, groups]
    }

    public static func sheetExchanges(id: String) -> [[String: Any]] {
        let qs = sheetQuestionnaires()
        return (0..<qs.count).map { n in
            let q = qs[n]
            let cards = (q["cards"] as? [[String: Any]]) ?? []
            let sent = (q["sent"] as? [String: String]) ?? [:]
            let open = cards.filter { sent[$0["key"] as? String ?? ""] == nil }.count
            var e = exchange(id, n, at: sheetStart + Double(n) * 600, reply: sheetReply(n), input: "Sheet turn \(n)", steps: 0)
            e["verdict"] = "needs-you"
            e["ask_state"] = open > 0 ? "open" : "settled"
            if open == 0 { e["settled_by"] = "keyed" }
            e["sheet"] = sheetID(n)
            e["sheet_count"] = cards.count
            e["sheet_cards"] = cards.prefix(8).map { c -> [String: Any] in ["key": c["key"] ?? "", "q": c["question"] ?? "", "rec": c["recommended"] ?? ""] }
            return e
        }
    }

    public static func sheetConversation() -> Conversation {
        Conversation(id: sheetSession, pane: "Answer sheet", exchanges: sheetExchanges(id: sheetSession), answerSheets: sheetQuestionnaires())
    }
}
