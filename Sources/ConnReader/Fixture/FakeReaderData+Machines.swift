// The made-up conversations of other machines (multi-machine slice X1): the `machines` block of a node with links, with this machine, one that is
// up, one that does not answer and one that needs an update, and the conversations two of them list. A far conversation is written as the reader
// serves it to a caller that does not send the machines header: under `m/<machine>/s/`, with no files and no answer sheet. Every word is invented.
import Foundation

extension FakeReaderData {
    public static let farSession = "00000000-0000-4000-8000-00000000fa01"
    public static let farIdleSession = "00000000-0000-4000-8000-00000000fa02"
    public static let farDownSession = "00000000-0000-4000-8000-00000000fa03"
    /// The machines' ids, which are their names too: the one that answers, the one that does not, and the one that needs an update.
    public static let farUpMachine = "lab-1", farDownMachine = "lab-2", farOldMachine = "lab-3"
    /// The absolute paths a far reply names: each would be a link in a conversation of this machine.
    public static let farPath = "/example/notes/plan.md", farDataPath = "/example/notes/data.tsv"
    /// When the machine that does not answer stopped answering, and when its list last changed: half an hour and an hour before the index was built.
    public static let farDownSince = 1_797_000_000.0 - 1800, farListedAt = 1_797_000_000.0 - 3600

    /// The index's `machines` block: this machine first, as the reader writes it, with what the other nodes' hellos say they can do.
    public static func fixtureMachines() -> [[String: Any]] {
        [["id": "here", "label": "here", "self": true, "status": "up"],
         ["id": farUpMachine, "label": farUpMachine, "tier": "admin", "status": "up", "sessions": 3, "shadowed": 1, "as_of": 1_797_000_000.0, "caps": ["send", "upload", "files"]],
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
                 "The checks pass. The notes are in \(farPath) and the table is in `\(farDataPath)`.\n\n```sh\nmake test\n```", steps: [ran]),
            turn(1, "What is left to do?", para(120, "note") + "\n\n" + asking, ["verdict": "needs-you", "ask_state": "open", "ask_lines": [3]]),
            turn(2, "Sum it up in one line.", "Done: the list is in `\(farPath)`."),
        ]
    }

    public static func farOutputs(id: String) -> [String: String] { ["\(uid(id, 0)):0": "12 passed\n0 failed\nok"] }

    /// The three far conversations, in list order: a working one and an idle one on the machine that is up, one on the machine that is down.
    public static func farConversations() -> [Conversation] {
        func pane(_ label: String, _ status: String) -> [String: Any] { ["pane": ["label": label, "live": true, "status": status]] }
        return [
            Conversation(id: farSession, pane: "far-review", exchanges: farExchanges(id: farSession), outputs: farOutputs(id: farSession), needs: 1,
                         entryFields: pane("far-review", "working"), machine: farUpMachine),
            Conversation(id: farIdleSession, pane: "far-notes", exchanges: exchanges(id: farIdleSession, turns: 4, seed: 71, start: 1_796_800_000),
                         entryFields: pane("far-notes", "idle"), machine: farUpMachine),
            Conversation(id: farDownSession, pane: "far-build", exchanges: exchanges(id: farDownSession, turns: 3, seed: 72, start: 1_796_700_000),
                         entryFields: pane("far-build", "working"), machine: farDownMachine),
        ]
    }
}
