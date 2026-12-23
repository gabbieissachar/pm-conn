// The made-up conversation of slice C4 (the asks box, README "The native reader"): a reply that asks, folded with its box, the same opened, a typed
// ask with more cards than the box lists, a settled ask, an ask with no line beyond the first two, and replies that ask but have nothing to list.
// Every word is invented. Registered in `fixtureConversations` with one line.
import Foundation

extension FakeReaderData {
    /// The session id of the "Asks box" conversation (the third made-up session that ends in a digit, after the chrome one).
    public static let asksBoxSession = "00000000-0000-4000-8000-000000000004"

    /// The answer sheet id a turn of this conversation names (`<8 characters of the session>:<epoch>`).
    public static func asksBoxSheet(_ n: Int) -> String { "\(asksBoxSession.prefix(8)):\(1_796_000_000 + n * 600)" }

    /// The three questions turn 0 asks, in its lines 5 to 7 (the first ones are the heading and a paragraph, which stay in the clipped reply).
    public static let asksBoxQuestions = ["Which of the two layouts should I ship first?", "Should the old export stay for one more release?", "Do I also fix the reload in this change?"]

    public static func asksBoxExchanges(id: String) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        func turn(_ n: Int, _ reply: String, _ fields: [String: Any]) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: "Asks box turn \(n)", steps: 0)
            for (k, v) in fields { e[k] = v }
            return e
        }
        func cards(_ n: Int) -> [[String: Any]] {
            (1...n).map { ["key": "E\($0)", "q": "Which `option \($0)` do you want for the **\(words[$0 % words.count])**?", "rec": $0 % 2 == 1 ? "take option \($0)" : ""] }
        }
        let open: [String: Any] = ["verdict": "needs-you", "ask_state": "open"]
        func merged(_ more: [String: Any]) -> [String: Any] { open.merging(more) { $1 } }

        var out: [[String: Any]] = []
        // 0: 200 words, three asking lines (5, 6, 7) behind the fold: the box lists them. The first paragraph fills the clipped part, so the list is the fold's.
        out.append(turn(0, "## What I found\n\n" + para(85, "found") + "\n\nThree things need your call:\n- " + asksBoxQuestions.joined(separator: "\n- ") + "\n\n" + para(80, "after"), merged(["ask_lines": [5, 6, 7]])))
        // 1: a typed ask with six cards and a sheet of nine: the box lists four and "and 5 more in the answer sheet", and stays when the reply is opened.
        out.append(turn(1, para(120, "typed"), merged(["typed": ["id": "r1"], "sheet": asksBoxSheet(1), "sheet_cards": cards(6), "sheet_count": 9])))
        // 2: a settled ask with a sheet: no box, and the link reads "Answered · open the answer sheet".
        out.append(turn(2, para(150, "settled"), ["verdict": "needs-you", "ask_state": "settled", "settled_by": "keyed", "sheet": asksBoxSheet(2), "sheet_cards": cards(2), "ask_lines": [3, 4]]))
        // 3: the only asking lines are lines 0 and 1, which the clipped reply shows anyway: no box, but it folds.
        out.append(turn(3, "Which one do you want?\nAnd should I start now?\n" + para(120, "plain"), merged(["ask_lines": [0, 1]])))
        // 4: a sheet of three cards on a reply that is not a typed ask: three rows and no count, the link "Answer sheet →", and the box goes when it is opened.
        out.append(turn(4, para(110, "cards"), merged(["sheet": asksBoxSheet(4), "sheet_cards": cards(3)])))
        // 5: a long open ask with nothing to list (as slice B's): it folds, with no box.
        out.append(turn(5, para(120, "bare") + "\n\nWhich of the two should I take?", open))
        // 6: a short reply that asks: nothing is folded, so there is no box.
        out.append(turn(6, "A short reply.\nWhich do you prefer?\nAnd when?", merged(["ask_lines": [1, 2]])))
        return out
    }

    public static func asksBoxConversation() -> Conversation {
        Conversation(id: asksBoxSession, pane: "Asks box", exchanges: asksBoxExchanges(id: asksBoxSession))
    }
}
