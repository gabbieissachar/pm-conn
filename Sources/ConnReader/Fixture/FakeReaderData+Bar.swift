// Made-up conversations for the message bar's checks (slice D1): a conversation with a reply to point at, a reply with steps to ask about, and
// a second conversation, so a draft can be kept across a switch. Every word is invented. A check writes them to a temporary folder and reads
// them as it reads any reader folder; no pane and no reader server is behind them.
import Foundation

extension FakeReaderData {
    /// The two conversations' session ids (UUID-shaped, as the reader's send route wants).
    public static let barSessions = ["00000000-0000-4000-8000-0000000000b1", "00000000-0000-4000-8000-0000000000b2"]
    /// When the first conversation's turns were written (turn n is `barStart + n * 600`), so a check can name the pointer's time.
    public static let barStart = 1_796_000_000.0

    /// `arrived` adds the turn a sent message makes: your words, at `at`, as the session's log would hold them.
    public static func barConversations(arrived: String? = nil, at: Double = 0) -> [Conversation] {
        let a = barSessions[0], b = barSessions[1]
        func turn(_ id: String, _ n: Int, reply: String, steps: Int = 0, _ fields: [String: Any] = [:]) -> [String: Any] {
            var e = exchange(id, n, at: barStart + Double(n) * 600, reply: reply, input: "Bar turn \(n): please check the cart totals", steps: steps)
            for (k, v) in fields { e[k] = v }
            return e
        }
        var withSteps = turn(a, 1, reply: "I ran the checks and read the cart code. Two files changed.", steps: 3)
        var steps: [[String: Any]] = (0..<3).map { step("ran", turn: 1, index: $0, notesBefore: 0) }.map { var s = $0; s["f"] = nil; return s }
        steps[0]["c"] = "swift test --filter CartTests"; steps[0]["s"] = "swift test --filter CartTests"; steps[0]["at"] = barStart + 600 + 5
        withSteps["steps"] = steps
        withSteps["verdict"] = "no-action"
        var first = [
            turn(a, 0, reply: "## Plan for the cart\n\nWe ship the new totals on Friday, after the review.\n\n- Check the rounding\n- Check the refunds", ["verdict": "needs-you", "ask_state": "open"]),
            withSteps,
            turn(a, 2, reply: "Done. The totals match to the cent.", ["verdict": "none"]),
        ]
        if let arrived { first.append(turn(a, 3, reply: "On it.", ["source": "captain", "input": arrived, "at": at, "reply_at": at + 5, "verdict": "none"])) }
        let second = [turn(b, 0, reply: "Ready when you are.", ["verdict": "none"])]
        return [Conversation(id: a, pane: "Cart agent", exchanges: first), Conversation(id: b, pane: "Other agent", exchanges: second)]
    }

    /// The conversation of the check of the comment key in a table: one reply with a small table. It is apart from the two above, whose replies are read word for word.
    public static let barTableSession = "00000000-0000-4000-8000-0000000000b3"
    public static func barTableConversation() -> Conversation {
        let reply = "## Stock\n\n| Shipment | Count |\n|---|---|\n| apples | 3 |\n| pears | 5 |"
        let turn = exchange(barTableSession, 0, at: barStart, reply: reply, input: "Table turn: what came in?", steps: 0)
        return Conversation(id: barTableSession, pane: "Table agent", exchanges: [turn])
    }
}
