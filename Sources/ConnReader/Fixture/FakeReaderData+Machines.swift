// The made-up conversations of other machines (multi-machine slice X1): the `machines` block of a node with links, with this machine, one that is
// up, one that does not answer and one that needs an update, and the conversations two of them list. A far conversation is written as the reader
// serves it to a caller that sends the machines header: under `m/<machine>/s/`, its files listed with that machine in their ids, and its answer
// sheet (the first one's asking reply has a typed ask) under `m/<machine>/a/`. Every word is invented.
import Foundation

extension FakeReaderData {
    public static let farSession = "00000000-0000-4000-8000-00000000fa01"
    public static let farIdleSession = "00000000-0000-4000-8000-00000000fa02"
    public static let farDownSession = "00000000-0000-4000-8000-00000000fa03"
    /// The machines' ids, which are their names too: the one that answers, the one that does not, and the one that needs an update.
    public static let farUpMachine = "lab-1", farDownMachine = "lab-2", farOldMachine = "lab-3"
    /// The absolute paths a far reply names: each would be a link in a conversation of this machine.
    public static let farPath = "/example/notes/plan.md", farDataPath = "/example/notes/data.tsv"
    /// The ids of the far session's made-up files, each with its machine: the two the replies name, a page and a picture.
    public enum FarFileID {
        public static let plan = farUpMachine + ".fa00000001", data = farUpMachine + ".fa00000002", page = farUpMachine + ".fa00000003",
                          shot = farUpMachine + ".fa00000004"
    }
    public static let farPagePath = "/example/notes/site.html", farShotPath = "/example/notes/shot.png"
    /// The far session's `documents` map, in the light records' shape (`kind` is absent for markdown).
    public static func farDocuments() -> [String: [String: Any]] {
        func rec(_ id: String, _ path: String, kind: String? = nil) -> [String: Any] {
            var r: [String: Any] = ["id": id, "name": String(path.split(separator: "/").last ?? ""), "path": path, "dir": "/example/notes", "mtime": 1_796_900_000.0, "machine": farUpMachine]
            if let kind { r["kind"] = kind; r["size"] = 2048 } else { r["lazy"] = true }
            return r
        }
        return [FarFileID.plan: rec(FarFileID.plan, farPath), FarFileID.data: rec(FarFileID.data, farDataPath, kind: "text"),
                FarFileID.page: rec(FarFileID.page, farPagePath, kind: "html"), FarFileID.shot: rec(FarFileID.shot, farShotPath, kind: "image")]
    }
    /// When the machine that does not answer stopped answering, and when its list last changed: half an hour and an hour before the index was built.
    public static let farDownSince = 1_797_000_000.0 - 1800, farListedAt = 1_797_000_000.0 - 3600

    /// The index's `machines` block: this machine first, as the reader writes it, with what the other nodes' hellos say they can do.
    public static func fixtureMachines() -> [[String: Any]] {
        [["id": "here", "label": "here", "self": true, "status": "up"],
         ["id": farUpMachine, "label": farUpMachine, "tier": "admin", "status": "up", "sessions": 3, "shadowed": 1, "as_of": 1_797_000_000.0, "caps": ["send", "upload", "files", "view", "kept", "hidden"]],
         ["id": farDownMachine, "label": farDownMachine, "tier": "peer", "status": "down", "since": farDownSince, "listed_at": farListedAt, "sessions": 1],
         ["id": farOldMachine, "label": farOldMachine, "tier": "peer", "status": "needs_update", "mine": ["api": 6], "theirs": ["api": 4], "sessions": 0]]
    }

    /// Three turns with everything that would act on this machine in a local conversation: a long reply with absolute paths and a code box, an
    /// open ask with an asking line that names a path, and steps whose output is asked for.
    public static func farExchanges(id: String) -> [[String: Any]] {
        let t0 = 1_796_900_000.0
        func turn(_ n: Int, _ input: String, _ reply: String, _ fields: [String: Any] = [:], steps: [[String: Any]] = []) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: input, steps: 0)
            e["verdict"] = "no-action"
            e["steps"] = steps
            e["tools"] = steps.count
            for (k, v) in fields { e[k] = v }
            return e
        }
        var ran = step("ran", turn: 0, index: 0, notesBefore: 0)
        ran["s"] = "make test 2>&1 | tail -20"; ran["c"] = "make test 2>&1 | tail -20"; ran["l"] = 3; ran["z"] = 21; ran["n"] = "Bash"; ran["f"] = nil
        let asking = "Should I replace \(farPath) with the new list?"
        return [
            turn(0, "Run the checks and write down what you found.",
                 "The checks pass. The notes are in \(farPath) and the table is in `\(farDataPath)`.\n\n```sh\nmake test\n```",
                 ["documents": [FarFileID.plan, FarFileID.data]], steps: [ran]),
            turn(1, "What is left to do?", para(120, "note") + "\n\n" + asking,
                 ["verdict": "needs-you", "ask_state": "open", "ask_lines": [3], "typed": ["cards": farCalls.count], "sheet": farSheetID(id),
                  "sheet_count": farCalls.count, "sheet_cards": farCalls.map { ["key": $0.key, "q": $0.question, "rec": $0.options[0]] }]),
            turn(2, "Sum it up in one line.", "Done: the list is in `\(farPath)`.", ["documents": [FarFileID.plan, FarFileID.page, FarFileID.shot]]),
        ]
    }

    public static func farOutputs(id: String) -> [String: String] { ["\(uid(id, 0)):0": "12 passed\n0 failed\nok"] }

    /// When the far asking reply was written, and the id its turn's link and its sheet carry.
    public static let farAskedAt = 1_796_900_000.0 + 660
    public static func farSheetID(_ id: String = farSession) -> String { "\(id.prefix(8)):\(Int(farAskedAt))" }
    /// The far asking reply's two calls; the first names a path of that machine.
    static let farCalls: [(key: String, question: String, options: [String])] = [
        ("A1", "Replace \(farPath) with the new list?", ["yes", "no"]), ("A2", "Keep the old list as a copy?", ["keep", "drop"]),
    ]

    /// The far conversation's `a/` object: a typed ask whose first call is held in that machine's backlog. Its `session` is the conversation's, as the
    /// near node sets it.
    public static func farQuestionnaire(id: String = farSession) -> [String: Any] {
        var cards = farCalls.map { c in sheetCard(c.key, c.question, c.options.enumerated().map { ($0.element, "", $0.offset == 0) }, recommended: c.options[0]) }
        cards[0]["typed"] = ["state": "open", "gate": ["task": "list-move", "mode": "release", "state": "open", "reason": "waiting for your call on the list"]] as [String: Any]
        return ["title": "The new list", "intro": "Two calls about the list.", "cards": cards, "groups": [Any](), "resolved": [Any](), "locked": [Any](),
                "corrections": [Any](), "left_out": [Any](), "session": id, "at": farAskedAt, "reply": "Should I replace the list?", "sent": [String: Any](),
                "typed": ["sha": "1f2e3d4c", "kind": "decision", "home": "main", "created_at": farAskedAt - 30,
                          "writer": ["role": "leader", "session": "9a8b7c6d", "task": "list-move", "captain_driven": false],
                          "checks": ["linked": true, "unmodified": true, "writer": true], "chat": [Any](), "lag": [Any](), "closed": [Any](), "open": ["A1", "A2"]] as [String: Any]]
    }

    /// The three far conversations, in list order: a working one and an idle one on the machine that is up, one on the machine that is down.
    public static func farConversations() -> [Conversation] {
        func pane(_ label: String, _ status: String) -> [String: Any] { ["pane": ["label": label, "live": true, "status": status]] }
        return [
            Conversation(id: farSession, pane: "far-review", exchanges: farExchanges(id: farSession), outputs: farOutputs(id: farSession),
                         objectFields: ["documents": farDocuments()], needs: 1, answerSheets: [farQuestionnaire()], entryFields: pane("far-review", "working"),
                         machine: farUpMachine),
            Conversation(id: farIdleSession, pane: "far-notes", exchanges: exchanges(id: farIdleSession, turns: 4, seed: 71, start: 1_796_800_000),
                         entryFields: pane("far-notes", "idle"), machine: farUpMachine),
            Conversation(id: farDownSession, pane: "far-build", exchanges: exchanges(id: farDownSession, turns: 3, seed: 72, start: 1_796_700_000),
                         entryFields: pane("far-build", "working"), machine: farDownMachine),
        ]
    }
}
