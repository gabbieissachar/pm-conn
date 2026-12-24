// Made-up conversations in the reader's file layout (`index.json`, `s/<id>.json`, `n/<id>.json`), for a fixture launch, the checks,
// the tests and the iPhone app (decision NR4=b: made-up data only). Seeded, so a run is repeatable. Every word is invented; no real
// conversation, person or project is in it.
import Foundation

public enum FakeReaderData {
    /// A word that only a few turns carry (turns 50, 1,500 and 2,950 of a long conversation), for a find of a rare word.
    public static let rareWord = "quartzlynx"
    /// A word that only sits inside table cells, for a find inside a table.
    public static let tableWord = "zebrastamp"
    /// The turn id of the fixture's table turn and of the long conversation's turn N.
    public static func uid(_ conversation: String, _ n: Int) -> String { "t\(conversation.prefix(8))-\(n)" }

    struct Rand {
        var s: UInt64
        mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
        mutating func pick<T>(_ xs: [T]) -> T { xs[int(xs.count)] }
    }

    static let words = ["checkout", "cart", "ledger", "refund", "branch", "review", "measure", "window", "table", "column", "reader",
                        "turn", "build", "cache", "layout", "scroll", "pool", "grid", "status", "report", "metric", "change", "shape",
                        "merchant", "storefront", "payload", "stamp", "queue", "probe", "index", "folder", "summary", "finding"]

    static func sentence(_ r: inout Rand, _ n: Int) -> String {
        var out: [String] = []
        for i in 0..<n {
            var w = r.pick(words)
            if i == 0 { w = w.prefix(1).uppercased() + w.dropFirst() }
            if r.int(14) == 0 { w = "`\(w)_\(r.int(90))`" } else if r.int(18) == 0 { w = "**\(w)**" }
            out.append(w)
        }
        return out.joined(separator: " ") + "."
    }

    static func table(_ r: inout Rand, cols: Int, rows: Int, mark: Bool) -> String {
        var t = "| " + (0..<cols).map { "Col \($0 + 1) \(r.pick(words))" }.joined(separator: " | ") + " |\n"
        t += "|" + String(repeating: "---|", count: cols) + "\n"
        for row in 0..<rows {
            var cells: [String] = []
            for c in 0..<cols {
                if mark && row == rows - 1 && c == cols - 1 { cells.append("\(tableWord) \(row + 1)"); continue }
                cells.append(r.int(5) == 0 ? "`\(r.pick(words))`" : "\(r.pick(words)) \(r.int(1000))")
            }
            t += "| " + cells.joined(separator: " | ") + " |\n"
        }
        return t
    }

    /// A reply in the shape agents write them: headings, paragraphs, lists, code, now and then a wide table and a link.
    static func reply(_ r: inout Rand, turn n: Int) -> String {
        var t = "## Step \(n): \(r.pick(words)) \(r.pick(words))\n\n"
        for _ in 0..<(1 + r.int(3)) { t += (0..<(2 + r.int(4))).map { _ in sentence(&r, 8 + r.int(14)) }.joined(separator: " ") + "\n\n" }
        if n == 50 || n == 1500 || n == 2950 { t += "The \(rareWord) note sits here once.\n\n" }
        if r.int(3) == 0 { t += "- \(sentence(&r, 6))\n- \(sentence(&r, 5))\n  - \(sentence(&r, 4))\n- \(sentence(&r, 7))\n\n" }
        if r.int(4) == 0 { t += "```sh\n" + (0..<(2 + r.int(8))).map { _ in "grep -rn \"\(r.pick(words))\" Sources/ | " + String(repeating: "cut -c1-80 | ", count: r.int(12)) + "head" }.joined(separator: "\n") + "\n```\n\n" }
        if n % 5 == 2 || r.int(4) == 0 { t += table(&r, cols: 4 + r.int(11), rows: 2 + r.int(7), mark: n % 25 == 7) + "\n" }
        if r.int(5) == 0 { t += "See [the \(r.pick(words)) notes](https://example.com/\(r.pick(words))/\(n)).\n" }
        return t
    }

    /// One made-up tool step in the shape the reader's build writes (`k` kind, `s` one-line summary, `p` file, `f` failed, `a`/`r` lines added
    /// and removed, `o` how many working notes came before it).
    static func step(_ kind: String, turn n: Int, index i: Int, notesBefore: Int) -> [String: Any] {
        let w = words[(n + i) % words.count]
        var s: [String: Any] = ["k": kind, "o": notesBefore]
        switch kind {
        case "ran": s["s"] = "grep -rn \(w) Sources/ | head"; if (n + i) % 11 == 0 { s["f"] = true }
        case "read": s["s"] = "Sources/Area/\(w.capitalized).swift"; s["p"] = s["s"]
        case "edited": s["s"] = "Sources/Area/\(w.capitalized).swift"; s["p"] = s["s"]; s["a"] = 3 + i; s["r"] = i
        default: s["s"] = "\(w) \(n)"
        }
        return s
    }

    static func exchange(_ conversation: String, _ n: Int, at: Double, reply: String, input: String, steps: Int) -> [String: Any] {
        let kinds = ["ran", "read", "edited", "searched"]
        let notes = n % 4 == 0 ? ["Looking at the \(words[n % words.count]) first."] : []
        let open = n % 37 == 36
        var e: [String: Any] = ["uid": uid(conversation, n), "label": n % 9 == 0 ? "Wake-up" : "You", "input": input, "at": at, "reply": reply, "reply_at": at + 60,
                                "reply_words": reply.split(whereSeparator: \.isWhitespace).count, "narration": notes, "tools": steps,
                                "steps": (0..<steps).map { step(kinds[($0 + n) % 4], turn: n, index: $0, notesBefore: notes.isEmpty || $0 < 2 ? 0 : 1) },
                                "verdict": open ? "needs-you" : (n % 3 == 0 ? "no-action" : "none")]
        if open { e["ask_state"] = "open" }
        return e
    }

    /// A long reply folds its tables behind "Show full reply", so a measurement that sweeps through every table of a made-up conversation gives
    /// its replies with a table a word count (`reply_words`, which the fold reads) at the fold's limit: they show whole, as before the folds
    /// existed. Until slice C4 these replies were made open asks, which were never folded; an open ask folds like any reply now.
    public static func tablesNeverFold(_ exchanges: [[String: Any]]) -> [[String: Any]] {
        exchanges.map { e in
            guard (e["reply"] as? String)?.contains("|---") == true else { return e }
            var e = e; e["reply_words"] = Clip.limitWords; return e
        }
    }

    /// The exchanges of a made-up conversation of `turns` turns.
    public static func exchanges(id: String, turns: Int, seed: UInt64, from: Int = 0, start: Double = 1_796_000_000) -> [[String: Any]] {
        var r = Rand(s: seed &+ UInt64(from) &* 7919)
        return (from..<(from + turns)).map { n in
            exchange(id, n, at: start + Double(n) * 600, reply: reply(&r, turn: n), input: sentence(&r, 6 + r.int(20)), steps: r.int(9))
        }
    }

    /// The five markdown shapes in one conversation: a 14-column table, nested lists, long code lines, pictures and links.
    public static func fixtureExchanges(id: String) -> [[String: Any]] {
        var r = Rand(s: 5)
        let wide = table(&r, cols: 14, rows: 6, mark: true)
        let replies = [
            "## A wide table\n\nFourteen columns, wider than the column, so it scrolls sideways.\n\n" + wide + "\nAfter the table.",
            "## Nested lists\n\n1. First\n   - a bullet under it\n     - and one deeper\n2. Second with `code`\n3. Third\n\n- [x] done\n- [ ] not done",
            "## Long code lines\n\n```swift\nlet line = \"" + String(repeating: "a long line of code that goes on ", count: 10) + "\"\nprint(line)\n```",
            "## Pictures\n\n![A diagram of the cache](https://example.com/cache.png)\n\n![A local picture](images/local.png)",
            "## Links\n\nA [web link](https://example.com/notes) and a file `Sources/ConnReader/Mirror.swift`.",
        ]
        return replies.enumerated().map { exchange(id, $0.offset, at: 1_796_000_000 + Double($0.offset) * 600, reply: $0.element, input: "Show me shape \($0.offset + 1).", steps: 2) }
    }

    /// The conversation of the turn chrome (slice B): a fold, an open ask, each tag, code boxes, steps and messages, pictures and links.
    public static let chromeSession = "00000000-0000-4000-8000-000000000003"
    /// The markdown path the chrome conversation names by default: absolute, and not there. A check that opens it writes a file of its own in
    /// its own temporary folder and passes that path to `chromeExchanges(id:path:)`.
    public static let chromePath = "/example/notes/plan.md"
    /// The code of the first box of the chrome conversation (its Copy puts exactly this on the pasteboard).
    public static let chromeCode = "func total(_ items: [Int]) -> Int {\n    items.reduce(0, +)\n}\nprint(total([1, 2, 3]))"

    static func para(_ n: Int, _ tag: String) -> String { (1...n).map { "\(tag)\($0)" }.joined(separator: " ") }

    public static func chromeExchanges(id: String, path chromePath: String = FakeReaderData.chromePath) -> [[String: Any]] {
        var r = Rand(s: 17)
        let t0 = 1_796_000_000.0
        func turn(_ n: Int, _ reply: String, _ fields: [String: Any] = [:], steps: Int = 0) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: "Chrome turn \(n): " + (0..<4).map { _ in r.pick(words) }.joined(separator: " "), steps: steps)
            for (k, v) in fields { e[k] = v }
            return e
        }
        let dataPath = (chromePath as NSString).deletingLastPathComponent + "/data.tsv"
        let table = "| Item | Count | Note |\n|---|---|---|\n| apples | 3 | \(tableWord) |\n| pears | 5 | fine |"
        var out: [[String: Any]] = []
        // 0: a long reply that folds: three paragraphs, then a code box and a table that stay behind the fold.
        out.append(turn(0, para(60, "alpha") + "\n\n" + para(60, "beta") + "\n\n```swift\n" + chromeCode + "\n```\n\n" + table + "\n\nThe end of the long reply.", ["verdict": "no-action"]))
        // 1: a long reply that asks you something still open, with no asking line past the first two and no sheet: it folds (slice C4) and has no box.
        out.append(turn(1, para(300, "gamma") + "\n\nWhich of the two should I take?", ["verdict": "needs-you", "ask_state": "open"]))
        // 2 to 7: each tag.
        out.append(turn(2, "Keyed answers came in.", ["verdict": "needs-you", "ask_state": "settled", "settled_by": "keyed"]))
        out.append(turn(3, "Asked, and you wrote since without answering.", ["verdict": "needs-you", "ask_state": "quiet", "quiet_by": "wake-repeat"]))
        out.append(turn(4, "Answered in chat.", ["verdict": "needs-you", "ask_state": "settled", "settled_by": "chat", "typed": ["id": "r1"]]))
        out.append(turn(5, "", ["verdict": "none"], steps: 3))
        out.append(turn(6, "Answered below.", ["verdict": "none", "answered_below": true]))
        out.append(turn(7, "A reply that reminds you of open items.", ["verdict": "none", "reminder_lines": [2, 4]]))
        // 8: code boxes, a path and a code span that is only a path.
        out.append(turn(8, "A box with a language:\n\n```sh\ngrep -rn \"needle\" Sources/ | head\nls -la\n```\n\nAnd one with none:\n\n```\nplain text\nsecond line\n```\n\nThe plan is at \(chromePath) and `\(chromePath)` again, the table is in \(dataPath), but `cat \(chromePath)` is a command, `/clear` is not a file and docs/readme.md is relative.", ["verdict": "no-action"]))
        // 9: steps in two runs with messages between, one failed, one edit.
        var steps9: [[String: Any]] = (0..<7).map { step("ran", turn: 9, index: $0, notesBefore: 1) }
        steps9 += (0..<5).map { step($0 == 0 ? "edited" : "read", turn: 9, index: $0 + 7, notesBefore: 2) }
        steps9 = steps9.map { var s = $0; s["f"] = nil; return s }   // the generator fails some calls by turn number: here exactly one
        steps9[3]["f"] = true
        // What each step's sheet has to show (see `chromeOutputs`).
        let at9 = t0 + 9 * 600 + 5
        steps9[0]["c"] = "cd /r && grep -rn column Sources/ | head -20; echo done"; steps9[0]["l"] = 40; steps9[0]["z"] = 520; steps9[0]["n"] = "Bash"; steps9[0]["at"] = at9
        steps9[1]["c"] = "curl -s http://localhost/api/status | jq ."; steps9[1]["l"] = 30; steps9[1]["z"] = 400; steps9[1]["of"] = "json"; steps9[1]["n"] = "Bash"; steps9[1]["at"] = at9 + 1
        steps9[2]["c"] = "cat ~/.config/example/settings"; steps9[2]["h"] = true; steps9[2]["l"] = 3; steps9[2]["n"] = "Bash"
        steps9[3]["c"] = "make test 2>&1 | tail -80"; steps9[3]["l"] = 80; steps9[3]["z"] = 9000; steps9[3]["t"] = "FAILED test_mirror: expected 3 tables, got 2"; steps9[3]["n"] = "Bash"
        steps9[4]["c"] = "true"; steps9[4]["n"] = "Bash"
        steps9[5]["c"] = "ls Sources/Area"; steps9[5]["l"] = 5; steps9[5]["n"] = "Bash"
        steps9[6]["c"] = "echo hi"; steps9[6]["l"] = 3; steps9[6]["z"] = 12; steps9[6]["n"] = "Bash"
        steps9[7]["d"] = (0..<20).map { $0 % 7 == 3 ? "-old line \($0)" : $0 % 7 == 0 ? "~" : "+new line \($0)" }.joined(separator: "\n"); steps9[7]["x"] = true; steps9[7]["n"] = "Edit"
        for i in 8..<12 { steps9[i]["l"] = 120; steps9[i]["n"] = "Read" }
        out.append(turn(9, "Done: twelve steps in two runs.", ["verdict": "no-action", "steps": steps9, "tools": 12, "narration": ["First I looked around.", para(300, "note") + " and then a long message that folds."]]))
        // 10: ten messages with a call between each, so the older ones sit behind a count.
        out.append(turn(10, "", ["verdict": "none", "steps": (0..<10).map { step("ran", turn: 10, index: $0, notesBefore: $0 + 1) }, "tools": 10, "narration": (1...10).map { "Message \($0) on the way." }]))
        // 11: pictures and links.
        out.append(turn(11, "A web picture ![A diagram of the cache](https://example.com/cache.png) and a local one ![A local picture](images/local.png) and one with no description ![](https://example.com/x.png).\n\nA [web link](https://example.com/notes).", ["verdict": "no-action"]))
        // 12: stopped.
        out.append(turn(12, "Part of a reply", ["verdict": "none", "stopped": true]))
        return out
    }

    /// The outputs the chrome conversation's step sheets fetch, by `<turn id>:<step number>` (turn 9's steps; see `chromeExchanges`).
    public static func chromeOutputs(id: String) -> [String: String] {
        let u = uid(id, 9)
        func numbered(_ n: Int, _ word: String) -> String { (1...n).map { "\(word) \($0)" }.joined(separator: "\n") }
        return [
            "\(u):0": numbered(40, "match"),
            "\(u):1": "{\n" + (1...29).map { "  \"field\($0)\": \($0)," }.joined(separator: "\n") + "\n}",
            "\(u):3": numbered(80, "test output line") + "\nFAILED test_mirror: expected 3 tables, got 2",
            "\(u):6": "hi\nthere\nyou",
        ]
    }

    public struct Conversation {
        public let id: String
        public let pane: String
        public let exchanges: [[String: Any]]
        /// The tool output of the conversation's steps by `<turn id>:<step number>` (written as `steps/<id>.json`); none for most.
        public let outputs: [String: String]
        /// Fields of the conversation's object beside `id` and `exchanges` (the files it lists under `documents`, a leader's record), written as given.
        public let objectFields: [String: Any]
        /// The open asks the index entry says the conversation has (`needs`), for the header's picker; and, when `pane` is empty, no `pane` at all in the entry (a closed pane).
        public let needs: Int
        /// False writes the label the way the reader keeps it for a pane that closed, `{label, live: false}`, where true writes the plain label of a live pane.
        public let paneLive: Bool
        /// The conversation's answer sheets (slice D4): the `questionnaires` of its `a/<id>.json`, written with the index's `sheets` entry for it; none for most.
        public let answerSheets: [[String: Any]]
        /// Fields of the conversation's index entry, over the ones written from the rest (the header's `home`, `where`, `reopened` and a pane record).
        public let entryFields: [String: Any]
        /// The linked machine the conversation lives on: it is written under `m/<machine>/` with `machine` on its entry (multi-machine X1).
        public let machine: String?
        public init(id: String, pane: String, exchanges: [[String: Any]], outputs: [String: String] = [:], objectFields: [String: Any] = [:], needs: Int = 0, paneLive: Bool = true, answerSheets: [[String: Any]] = [], entryFields: [String: Any] = [:], machine: String? = nil) {
            self.id = id; self.pane = pane; self.exchanges = exchanges; self.outputs = outputs; self.objectFields = objectFields; self.needs = needs; self.paneLive = paneLive; self.answerSheets = answerSheets; self.entryFields = entryFields; self.machine = machine
        }
    }

    /// Writes conversations into a folder in the reader's layout: `index.json`, each `s/<id>.json`, and a newest object for a long
    /// one (its newest turns, as many as fit 300 KB, 10 to 150, as the reader's build writes them).
    public static func write(_ conversations: [Conversation], to folder: URL, asOf: Double = 1_797_000_000, machines: [[String: Any]] = []) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("s"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent("n"), withIntermediateDirectories: true)
        var entries: [[String: Any]] = []
        var sheets: [String: Any] = [:]
        for c in conversations {
            // Another machine's conversation sits under `m/<machine>/`, its outputs too (the folder source's layout).
            let place = c.machine.map { "m/\($0)/" } ?? ""
            if c.machine != nil { try fm.createDirectory(at: folder.appendingPathComponent("\(place)s"), withIntermediateDirectories: true) }
            if !c.outputs.isEmpty {
                try fm.createDirectory(at: folder.appendingPathComponent("\(place)steps"), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: ["status": "ok", "outputs": c.outputs]).write(to: folder.appendingPathComponent("\(place)steps/\(c.id).json"), options: .atomic)
            }
            let object: [String: Any] = ["id": c.id, "exchanges": c.exchanges].merging(c.objectFields) { mine, _ in mine }
            let data = try JSONSerialization.data(withJSONObject: object)
            try data.write(to: folder.appendingPathComponent("\(place)s/\(c.id).json"), options: .atomic)
            if !c.answerSheets.isEmpty {
                // Another machine's sheet sits beside its conversation, under `m/<machine>/a/`, as the reader lists it.
                try fm.createDirectory(at: folder.appendingPathComponent("\(place)a"), withIntermediateDirectories: true)
                let sheet = try JSONSerialization.data(withJSONObject: ["questionnaires": c.answerSheets] as [String: Any])
                try sheet.write(to: folder.appendingPathComponent("\(place)a/\(c.id).json"), options: .atomic)
                sheets[c.id] = ["object": "\(place)a/\(c.id).json", "stamp": stamp(sheet)] as [String: Any]
            }
            var entry: [String: Any] = ["id": c.id, "ids": [c.id], "object": "\(place)s/\(c.id).json", "stamp": stamp(data),
                                        "turns": c.exchanges.count, "needs": c.needs, "last": (c.exchanges.last?["at"] as? Double) ?? 0]
            if !c.pane.isEmpty { entry["pane"] = c.paneLive ? c.pane as Any : ["label": c.pane, "live": false] as Any }
            for (key, value) in c.entryFields { entry[key] = value }
            if let machine = c.machine { entry["machine"] = machine }
            // The reader serves no newest object for another machine's conversation.
            if data.count > 600_000 && c.machine == nil {
                var tail: [[String: Any]] = []
                var size = 0
                for e in c.exchanges.reversed() {
                    let n = (try? JSONSerialization.data(withJSONObject: e).count) ?? 0
                    if tail.count >= 150 || (tail.count >= 10 && size + n > 300_000) { break }
                    tail.insert(e, at: 0); size += n
                }
                let from = c.exchanges.count - tail.count
                // As the reader's build: the newest object carries what its turns name (the files, and who leads them).
                var first: [String: Any] = ["id": c.id, "from": from, "total": c.exchanges.count, "exchanges": tail]
                for key in ["documents", "agent", "leader"] { first[key] = object[key] }
                let newest = try JSONSerialization.data(withJSONObject: first)
                try newest.write(to: folder.appendingPathComponent("n/\(c.id).json"), options: .atomic)
                entry["newest"] = ["object": "n/\(c.id).json", "stamp": stamp(newest), "from": from]
            }
            entries.append(entry)
        }
        var index: [String: Any] = ["as_of": asOf, "conversations": entries]
        if !sheets.isEmpty { index["sheets"] = sheets }
        if !machines.isEmpty { index["machines"] = machines }
        try JSONSerialization.data(withJSONObject: index).write(to: folder.appendingPathComponent("index.json"), options: .atomic)
    }

    /// A short stamp of a file's bytes, as the reader's build writes one per object.
    static func stamp(_ d: Data) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        d.withUnsafeBytes { for b in $0 { h ^= UInt64(b); h = h &* 0x100000001b3 } }
        return String(h, radix: 16)
    }

    /// The fixture launch's folder: the five shapes on the first fixture agent's session, a 200-turn conversation on the second.
    public static let fixtureSessions = ["00000000-0000-4000-8000-000000000001", "00000000-0000-4000-8000-000000000002"]

    /// The made-up conversations a fixture launch and the iPhone app write, in this order (slice P0's seam). A slice adds its own in
    /// `FakeReaderData+<Slice>.swift` and one line here, in the slice map's order; it never edits another slice's conversation.
    public static let fixtureConversations: [@Sendable () -> Conversation] = [
        { Conversation(id: fixtureSessions[0], pane: "Shapes", exchanges: fixtureExchanges(id: fixtureSessions[0])) },
        { Conversation(id: fixtureSessions[1], pane: "Two hundred turns", exchanges: exchanges(id: fixtureSessions[1], turns: 200, seed: 11)) },
        { Conversation(id: chromeSession, pane: "Turn chrome", exchanges: chromeExchanges(id: chromeSession), outputs: chromeOutputs(id: chromeSession)) },
        { filesConversation() },  // slice D5
        { asksBoxConversation() },   // C4
        { linksConversation() },
        { linksTargetConversation() },
        { Conversation(id: marksSession, pane: "Marks", exchanges: marksExchanges(id: marksSession)) },
        { navigationConversation() },  // C2
        { sheetConversation() },   // D4
        { farConversations()[0] },  // multi-machine X1: another machine's, on a machine that answers
        { farConversations()[1] },
        { farConversations()[2] },  // and on one that does not
    ]

    public static func writeFixture(to folder: URL) throws {
        try write(fixtureConversations.map { $0() }, to: folder, machines: fixtureMachines())
    }
}
