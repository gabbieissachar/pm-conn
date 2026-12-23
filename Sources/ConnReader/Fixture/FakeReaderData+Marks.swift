// The made-up conversation of slice C3's marks, and the stand-in store seeded with marks on it (3 pins, 2 hidden parts, 2 queued replies, and one pin in
// another conversation). Every word is invented. Foundation only: macOS and iOS.
import Foundation

extension FakeReaderData {
    /// The marks conversation. Its first eight characters differ from the other fixtures', so its turn ids (`t<8 characters>-<n>`) are its own.
    public static let marksSession = "mark0000-0000-4000-8000-000000000005"

    /// Twelve turns, each with a message and a reply: a long reply (folded) at 9 and an open ask at 10.
    public static func marksExchanges(id: String) -> [[String: Any]] {
        var r = Rand(s: 23)
        let t0 = 1_796_000_000.0
        return (0..<12).map { n in
            var reply = "## Marks turn \(n)\n\n" + sentence(&r, 10 + r.int(8)) + "\n\n" + sentence(&r, 12)
            if n == 9 { reply = "## A long reply\n\n" + para(60, "mark") + "\n\n" + para(60, "later") + "\n\nThe end." }
            if n == 10 { reply = "Which one should I take?\n\n- the first\n- the second" }
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: "Marks message \(n): " + sentence(&r, 6), steps: n % 3 == 0 ? 2 : 0)
            e["label"] = "You"
            e["verdict"] = n == 10 ? "needs-you" : "no-action"
            if n == 10 { e["ask_state"] = "open" } else { e["ask_state"] = nil }
            return e
        }
    }

    /// The stand-in store as a fixture launch and the iPhone app start it. Pins: turn 1's reply (with a label), turn 3's message and turn 5's reply of
    /// the marks conversation, and turn 30's reply of the 200-turn conversation. Hidden: turn 7's message and turn 8's reply. Queued: the replies of turns 4 and 6.
    public static func marksSeeded(now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 }) -> FixtureMarks {
        func key(_ conv: String, _ n: Int, _ part: MarkPart) -> String { MarksStore.key(uid(conv, n), part) }
        let m = marksSession, other = fixtureSessions[1]
        let t0 = 1_796_000_000.0
        let stamp = now() / 1000
        let pins = [Mark(key: key(other, 30, .reply), conv: other, at: t0 + 30 * 600 + 60, stamp: stamp - 10),
                    Mark(key: key(m, 5, .reply), conv: m, at: t0 + 5 * 600 + 60, stamp: stamp - 20),
                    Mark(key: key(m, 3, .message), conv: m, at: t0 + 3 * 600, stamp: stamp - 30),
                    Mark(key: key(m, 1, .reply), conv: m, at: t0 + 600 + 60, stamp: stamp - 40, description: "The plan for the week")]
        let hidden = [Mark(key: key(m, 7, .message), conv: m, at: t0 + 7 * 600, stamp: stamp - 50), Mark(key: key(m, 8, .reply), conv: m, at: t0 + 8 * 600 + 60, stamp: stamp - 60)]
        let queued = QueueEntry(conv: m, items: [QueueItem(key: key(m, 4, .reply), at: t0 + 4 * 600 + 60, queued: now() - 3_600_000), QueueItem(key: key(m, 6, .reply), at: t0 + 6 * 600 + 60, queued: now() - 1_800_000)], at: now())
        return FixtureMarks(pins: pins, hidden: hidden, queues: [queued], now: now)
    }
}
