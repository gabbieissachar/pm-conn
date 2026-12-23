// Two made-up conversations for the native reader's search (slice Q5 part B, the check `native-reader-search` and the iPhone check): the words the search looks for sit in a short
// reply, in a reply folded behind "Show full reply" (past the fold, with a table among them), in tool steps (one of them failed), in an instruction a Firstmate doorbell delivered, in
// a reply that needs you, and in a wake-up. The second conversation has some of the same words, so that All conversations has two groups. Every word is invented. Not in
// `fixtureConversations`: a fixture launch and the other checks never list them.
import Foundation

extension FakeReaderData {
    public static let searchSessionA = "00000000-0000-4000-8000-0000000005e1"
    public static let searchSessionB = "00000000-0000-4000-8000-0000000005e2"
    public static let searchLabelA = "Search A"
    public static let searchLabelB = "Search B"

    public static func searchExchanges(id: String) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        func turn(_ n: Int, source: String = "captain", label: String = "You", input: String, reply: String, _ fields: [String: Any] = [:]) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: input, steps: 0)
            e["source"] = source
            e["label"] = label
            e["verdict"] = "no-action"
            e["narration"] = [String]()
            e["steps"] = [[String: Any]]()
            e["tools"] = 0
            for (k, v) in fields { e[k] = v }
            return e
        }
        let long = (1...110).map { "filler\($0)" }.joined(separator: " ")
        var out: [[String: Any]] = []
        // 0: a word in your message and in a short reply.
        out.append(turn(0, input: "Where is the zanzibar manifest?", reply: "It is in the cargo folder, next to the quokka notes."))
        // 1: a long reply: the marmot and a table cell (okapi) sit past the fold, so they are found only in the words the closed fold hides.
        out.append(turn(1, input: "Show me the long report.", reply: long + "\n\nThe hidden marmot lives past the fold.\n\n| Animal | Count |\n|---|---|\n| okapi | 7 |\n| tapir | 2 |\n\nEnd of the report."))
        // 2: tool steps: the command and the file are searched, and one step failed.
        out.append(turn(2, input: "Run the list.", reply: "Ran it.", [
            "tools": 3,
            "steps": [["k": "ran", "s": "grep zanzibar cargo", "c": "grep zanzibar cargo/*", "o": 0],
                      ["k": "read", "s": "Read the list", "p": "src/okapi.txt", "o": 0],
                      ["k": "ran", "s": "build the quokka", "c": "make quokka", "f": true, "o": 0]]]))
        // 3: a Firstmate doorbell: its words are what it delivered, not the line that pointed to it.
        out.append(turn(3, source: "firstmate", label: "Firstmate", input: "doorbell: read your inbox", reply: "Rebased.", ["delivered": ["Rebase the zanzibar branch first."]]))
        // 4: a reply that needs you.
        out.append(turn(4, input: "Any word from the cargo?", reply: "Which zanzibar did you mean?", ["verdict": "needs-you", "ask_state": "open"]))
        // 5: a wake-up the builder folded: only its reply is searched.
        out.append(turn(5, source: "wake", label: "build watcher", input: "the build watcher rang", reply: "A quokka was seen.", ["folded": true]))
        // 6: the agent's own messages between its calls.
        out.append(turn(6, input: "Tell me what you did.", reply: "Done.", ["narration": ["Checked the marmot first.", "Then the zanzibar list."], "tools": 1, "steps": [["k": "ran", "s": "ls", "o": 1]]]))
        out.append(turn(7, input: "Thanks.", reply: "Welcome."))
        return out
    }

    public static func searchExchangesB(id: String) -> [[String: Any]] {
        let t0 = 1_796_100_000.0
        func turn(_ n: Int, input: String, reply: String) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: input, steps: 0)
            e["source"] = "captain"; e["label"] = "You"; e["verdict"] = "no-action"; e["narration"] = [String](); e["steps"] = [[String: Any]](); e["tools"] = 0
            return e
        }
        return [turn(0, input: "The zanzibar prices again.", reply: "They are fine."),
                turn(1, input: "And the okapi count?", reply: "Seven, as the okapi table says."),
                turn(2, input: "Anything else?", reply: "Nothing new.")]
    }

    public static func searchConversations() -> [Conversation] {
        [Conversation(id: searchSessionA, pane: searchLabelA, exchanges: searchExchanges(id: searchSessionA)),
         Conversation(id: searchSessionB, pane: searchLabelB, exchanges: searchExchangesB(id: searchSessionB))]
    }
}
