// The made-up leader conversation of slice Q6 (the page's wake-up rows, README "The native reader"): sixty turns, forty of them wake-ups. A leader's conversation is mostly the
// watcher's alerts and heartbeats, which the page folds: runs of twelve, seven and three that become one row each, a run of two and a single wake-up that stay rows, a wake-up that
// added something (one line and a card), a doorbell rung again and a change of session (divider lines), and a run at the very end. Some turns (38, 40 and 44, below the part the picture pair shows: the page draws a chip on a tagged turn, which is slice T's) carry a task tag, so By task is offered.
// It is drawn by the native reader and by the web page from the same files, so the two can be laid side by side. Every word is invented. Not in `fixtureConversations`: a fixture
// launch and the other checks never list it.
import Foundation

extension FakeReaderData {
    /// The session id of the "Wake-ups" conversation, and its pane's label.
    public static let wakesSession = "00000000-0000-4000-8000-0000000000e6"
    public static let wakesLabel = "Wake-ups"
    /// How many turns it has, how many of them are folded wake-ups, and where the closed runs begin and how long they are (turn number, length).
    public static let wakesTurns = 60
    public static let wakesFolded = 39
    public static let wakesRuns: [(first: Int, count: Int)] = [(2, 12), (16, 7), (25, 3), (46, 14)]
    /// The turns that are rows on their own (a run of two and a single wake-up), the wake-up that added something, the doorbell rung again, and the change of session.
    public static let wakesRowTurns = [29, 30, 32]
    public static let wakesLineTurn = 15
    public static let wakesDoorbellTurn = 23
    public static let wakesSessionTurn = 24
    /// The turn that asks and the turns with a task tag.
    public static let wakesAskTurn = 33

    public static func wakesExchanges(id: String) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        func turn(_ n: Int, source: String, label: String, input: String, reply: String, _ fields: [String: Any] = [:]) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 420, reply: reply, input: input, steps: 0)
            e["source"] = source
            e["label"] = label
            e["verdict"] = "no-action"
            e["narration"] = [String]()
            for (k, v) in fields { e[k] = v }
            return e
        }
        func wake(_ n: Int, _ label: String, reply: String = "Nothing new.", _ fields: [String: Any] = [:]) -> [String: Any] {
            var e = turn(n, source: "wake", label: label, input: "A watcher alert: " + label, reply: reply, ["folded": true, "verdict": "none"])
            if reply.isEmpty { e["tools"] = 2 }
            for (k, v) in fields { e[k] = v }
            return e
        }
        let task: [String: Any] = ["tags": [["task-a", "mentioned"]]]
        var out: [[String: Any]] = []
        for n in 0..<wakesTurns {
            switch n {
            case 0:
                out.append(turn(n, source: "captain", label: "You", input: "Check the build, and tell me when it is green.", reply: "On it. I will watch the build and answer when it is done."))
            case 1:
                out.append(turn(n, source: "firstmate", label: "Firstmate", input: "The instruction is waiting in your inbox. Please read it and answer.", reply: "Read it. The build is running."))
            case 2...13:
                out.append(wake(n, "heartbeat \(n - 1)", reply: n % 5 == 0 ? "" : "Nothing new.", [:]))
            case 14:
                out.append(turn(n, source: "captain", label: "You", input: "Any news from the build?", reply: "Not yet; the last check was clean."))
            case 15:
                // A wake-up that added something: the page draws one line and a card.
                out.append(turn(n, source: "wake", label: "signal: build done", input: "A watcher alert: the build is done", reply: "The build is done and green. The report is in the folder.", ["tools": 3, "steps": [step("ran", turn: n, index: 0, notesBefore: 0)]]))
            case 16...22:
                out.append(wake(n, "heartbeat \(n - 2)", reply: n == 18 ? "" : "Nothing new."))
            case 23:
                out.append(turn(n, source: "firstmate", label: "Firstmate", input: "The instruction is waiting in your inbox.", reply: "Read it.", ["repeat": true]))
            case 24:
                out.append(turn(n, source: "session", label: "Session aaaa0000, cleared later", input: "", reply: ""))
            case 25...27:
                out.append(wake(n, "heartbeat \(n - 10)"))
            case 28:
                out.append(turn(n, source: "captain", label: "You", input: "And the second build?", reply: "Queued; it starts when the first one ends."))
            case 29, 30:
                out.append(wake(n, "heartbeat \(n - 10)"))
            case 31:
                out.append(turn(n, source: "captain", label: "You", input: "Keep going.", reply: "Going."))
            case 32:
                out.append(wake(n, "a command whose label runs to two lines:\nsleep 600 && make check", reply: "The command is still running."))
            case 33:
                out.append(turn(n, source: "peer", label: "worker-alpha", input: "From a peer session: which of the two builds should go first?", reply: "Which of the two builds should go first?", ["verdict": "needs-you", "ask_state": "open"]))
            case 34...45:
                let who = ["captain", "firstmate", "peer"][n % 3]
                var rnd = Rand(s: UInt64(n) &* 977 &+ 5)
                out.append(turn(n, source: who, label: who == "captain" ? "You" : who == "firstmate" ? "Firstmate" : "worker-beta", input: "Turn \(n): " + sentence(&rnd, 6), reply: sentence(&rnd, 12), [38, 40, 44].contains(n) ? task : [:]))
            default:
                out.append(wake(n, "heartbeat \(n - 20)", reply: n % 7 == 0 ? "" : "Nothing new."))
            }
        }
        return out
    }

    public static func wakesConversation() -> Conversation {
        let leader: [String: Any] = ["dir": "/example/home", "board": "leader", "tasks": ["task-a": ["title": "Reader rows", "state": "open"]]]
        return Conversation(id: wakesSession, pane: wakesLabel, exchanges: wakesExchanges(id: wakesSession), objectFields: ["leader": leader])
    }

    /// A heartbeat that arrives at the end of the conversation, as the last run's next turn: folded, "Nothing new.".
    public static func wakesArrival(id: String, _ n: Int) -> [String: Any] {
        var e = exchange(id, n, at: 1_796_000_000 + Double(n) * 420, reply: "Nothing new.", input: "A watcher alert", steps: 0)
        e["source"] = "wake"; e["label"] = "heartbeat \(n - 20)"; e["folded"] = true; e["verdict"] = "none"; e["narration"] = [String]()
        return e
    }

    /// A long leader conversation for the cost of the rows: `turns` turns, mostly folded wake-ups in runs of 4 to 40, a message and a reply between them now and then.
    public static func wakesLong(id: String, turns: Int, seed: UInt64 = 21) -> [[String: Any]] {
        var rnd = Rand(s: seed)
        var out: [[String: Any]] = []
        var n = 0
        while n < turns {
            if n % 3 == 0 || out.isEmpty {
                var e = exchange(id, n, at: 1_796_000_000 + Double(n) * 420, reply: reply(&rnd, turn: n), input: sentence(&rnd, 6 + rnd.int(12)), steps: rnd.int(5))
                e["source"] = ["captain", "firstmate", "peer"][rnd.int(3)]
                e["verdict"] = "none"
                out.append(e); n += 1
                continue
            }
            let run = min(turns - n, 4 + rnd.int(37))
            for _ in 0..<run {
                var e = exchange(id, n, at: 1_796_000_000 + Double(n) * 420, reply: "Nothing new.", input: "A watcher alert", steps: 0)
                e["source"] = "wake"; e["label"] = "heartbeat \(n)"; e["folded"] = true; e["verdict"] = "none"; e["narration"] = [String]()
                out.append(e); n += 1
            }
        }
        return out
    }
}
