// The made-up conversation of slice Q2 (the page's palette and type, README "The native reader"): one turn from each source (you, Firstmate, a peer), each
// tag the page draws, a reply that needs you with its asks box, a long reply to show the reading width, a list, a quote, a heading, code spans, a code box, a table, a
// failed step and the agent's messages. It is drawn by the native reader and by the web page from the same files, so the two can be laid side by side (the check
// `native-reader-q2` writes the folder). Every word is invented. Not in `fixtureConversations`: a fixture launch and the other checks never list it.
import Foundation

extension FakeReaderData {
    /// The session id of the "Palette and type" conversation.
    public static let tokensSession = "00000000-0000-4000-8000-0000000000e2"
    public static let tokensLabel = "Palette and type"

    public static func tokensExchanges(id: String) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        func turn(_ n: Int, source: String, label: String, input: String, reply: String, _ fields: [String: Any] = [:]) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: input, steps: 0)
            e["source"] = source
            e["label"] = label
            e["verdict"] = "no-action"
            e["narration"] = [String]()
            for (k, v) in fields { e[k] = v }
            return e
        }
        let open: [String: Any] = ["verdict": "needs-you", "ask_state": "open"]
        let cards: [[String: Any]] = (1...3).map { ["key": "E\($0)", "q": "Which `option \($0)` do you want for the **\(words[$0 % words.count])**?", "rec": $0 % 2 == 1 ? "take option \($0)" : ""] }
        let table = "| Item | Count | Note |\n|---|---|---|\n| apples | 3 | fresh |\n| pears | 5 | `ripe` |\n| plums | 8 | a longer note that keeps going to the edge of the table |"
        let prose = "This paragraph is long on purpose. The page stops a line of prose at 35 rem however wide its box is, so in a wide window the words wrap well before the edge of the column, and the lines stay short enough to read. The native reader does the same now: the same paragraph in a window of 1,000 points wraps at 560 points, and in a window of 480 points it fills the width, as the page does under 35 rem."

        var out: [[String: Any]] = []
        // 0: you. A reply that needs you, long enough to fold, with a sheet of three cards: the yellow tag and the asks box over the fold.
        out.append(turn(0, source: "captain", label: "You", input: "Palette and type, turn 1: look at the colours first.",
                        reply: "## What I found\n\n" + prose + "\n\n- A list item with `inline code` in it\n- A second item, in **bold** and *italic*\n\n> A quote reads in the muted colour.\n\n" + para(60, "tail") + "\n\nWhich do you want?",
                        open.merging(["typed": ["id": "r1"], "sheet": "e2e2e2e2:1", "sheet_cards": cards, "sheet_count": 5, "ask_lines": [4, 5]]) { $1 }))
        // 1: Firstmate. A settled ask (the grey "Answered" chip), a code box and a table.
        out.append(turn(1, source: "firstmate", label: "Firstmate", input: "The instruction is waiting in your inbox. Please read it and answer.",
                        reply: "Done. The command and its numbers:\n\n```sh\nswift build -c release\n./run.sh --fixture --ui-check\n```\n\n" + table + "\n\nThat is all of it.",
                        ["verdict": "needs-you", "ask_state": "settled", "settled_by": "keyed"]))
        // 2: a peer. No tag, a link, steps with one that failed, and the agent's own messages between its calls.
        var steps = (0..<4).map { step($0 == 0 ? "edited" : "ran", turn: 2, index: $0, notesBefore: $0 == 2 ? 1 : 0) }
        steps = steps.map { var s = $0; s["f"] = nil; return s }
        steps[2]["f"] = true
        out.append(turn(2, source: "peer", label: "worker-alpha", input: "From a peer session: the build is done, please check it.",
                        reply: "Checked with `make check`. See [the notes](https://example.com/notes) for the numbers.\n\n" + prose,
                        ["steps": steps, "tools": 4, "narration": ["Reading the build log first.", "The second run failed; trying again with a smaller change."]]))
        // 3: a peer again. No reply, and a reminder: the grey "No reply" chip and the reminder chip.
        out.append(turn(3, source: "peer", label: "worker-beta", input: "From a peer session: nothing new on my side.", reply: "", ["verdict": "none", "reminder_lines": [2]]))
        // 4: you. Asked and not answered (the grey "Asked" chip) with a typed ask (the blue chip).
        out.append(turn(4, source: "captain", label: "You", input: "And the second thing? A short message.",
                        reply: "Which of the two should I take first?\n\n" + para(40, "ask"), ["verdict": "needs-you", "ask_state": "quiet", "quiet_by": "wake-repeat", "typed": ["id": "r2"]]))
        // 5: you. Answered below, and a reply that is only prose: the reading width.
        out.append(turn(5, source: "captain", label: "You", input: "One more, with a long paragraph in the reply.", reply: prose + "\n\n" + prose, ["verdict": "none", "answered_below": true]))
        return out
    }

    public static func tokensConversation() -> Conversation {
        Conversation(id: tokensSession, pane: tokensLabel, exchanges: tokensExchanges(id: tokensSession))
    }
}
