import Testing
import Foundation
@testable import ConnReader

/// A store clock a test moves by hand (the reader's queue clock is `Date.now()`, in milliseconds).
final class MarksTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double
    init(_ v: Double) { value = v }
    var ms: Double { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
}

/// Slice C3's pure marks rules: the stores' answers, the per-turn keys, a pin's one-line label, and the bodies of the changes. The stand-in for the
/// reader's stores is held to a recording of the real ones.
@Suite("Native reader marks: the store rules") struct MarksStoreTests {
    static let a = "aaaaaaaa1", b = "bbbbbbbb2", c = "cccccccc3"

    func data(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    func parse(_ d: Data) -> NSDictionary { (try! JSONSerialization.jsonObject(with: d)) as! NSDictionary }

    // MARK: The stand-in against the real stores

    @Test func theStandInAnswersExactlyAsTheRealStoresDid() async throws {
        let rec = try JSONSerialization.jsonObject(with: Data(MarksRecording.json.utf8)) as! [String: Any]
        let clock = MarksTestClock(1_797_000_000_000)
        let fixture = FixtureMarks(now: { clock.ms })
        var checked = 0, refused = 0
        for (name, kind) in [("pins", MarkKind.pin), ("hidden", .hide), ("queue", .queue)] {
            for entry in rec[name] as! [[String: Any]] {
                clock.ms = entry["clock"] as! Double
                let label = entry["label"] as! String
                let request = entry["request"] as! [String: Any]
                let answer = entry["answer"] as! [String: Any]
                if answer["ok"] as? Bool == true {
                    let got = try await fixture.write(kind, request)
                    let object = NSMutableDictionary(dictionary: parse(got))
                    #expect(object["status"] as? String == "ok", "\(name): \(label)")
                    object.removeObject(forKey: "status")
                    #expect(object.isEqual(to: answer["body"] as! NSDictionary), "\(name): \(label)\n got \(object)\n want \(answer["body"]!)")
                } else {
                    refused += 1
                    do { _ = try await fixture.write(kind, request); Issue.record("\(name): \(label) was refused by the real store and not by the stand-in") }
                    catch let e as ReaderWriteError {
                        #expect(e == .rejected(status: answer["status"] as! Int, code: answer["code"] as! String, message: answer["message"] as! String), "\(name): \(label)")
                    }
                }
                checked += 1
            }
        }
        #expect(checked == 38 && refused == 11, "checked=\(checked) refused=\(refused)")
        for (kind, key) in [(MarkKind.pin, "pinsRead"), (.hide, "hiddenRead"), (.queue, "queueRead")] {
            let object = NSMutableDictionary(dictionary: parse(try await fixture.read(kind)))
            object.removeObject(forKey: "status")
            #expect(object.isEqual(to: rec[key] as! NSDictionary), "\(key)")
        }
    }

    @Test func aQueuedReplyOlderThanFourteenDaysIsPrunedOnTheNextChangeAndRead() async throws {
        let clock = MarksTestClock(1_797_000_000_000)
        let old = QueueItem(key: "aaaaaaaa1:reply", at: 100, queued: 1_797_000_000_000 - 15 * 864e5)
        let fresh = QueueItem(key: "bbbbbbbb2:reply", at: 200, queued: 1_797_000_000_000 - 864e5)
        let fixture = FixtureMarks(queues: [QueueEntry(conv: "conv-one", items: [old, fresh], at: 5)], now: { clock.ms })
        let read = MarksStore.answer(.queue, try await fixture.read(.queue))
        // The store prunes on its own read too: the old reply is gone from the first read and the revision moved.
        guard case .queues(let rev, let list)? = read else { Issue.record("no list"); return }
        #expect(list.flatMap(\.items).map(\.key) == ["bbbbbbbb2:reply"] && rev == 2)
        let after = try await fixture.write(.queue, MarksStore.queueAddBody(conv: "conv-one", ids: ["conv-one"], key: "cccccccc3:reply", at: 300))
        guard case .queues(_, let list)? = MarksStore.answer(.queue, after) else { Issue.record("no list"); return }
        #expect(list.flatMap(\.items).map(\.key).sorted() == ["bbbbbbbb2:reply", "cccccccc3:reply"])
    }

    // MARK: Keys

    @Test func aKeyIsATurnIdAndAPart() {
        #expect(MarksStore.split("abcdef12-3456-4789-8abc-def012345678:reply")?.part == .reply)
        #expect(MarksStore.split("abcdef12:in")?.uid == "abcdef12")
        for bad in ["", ":in", "short:in", "abcdef12:out", "abcdef12", "abc def12:in", "abcdef12:reply:in", String(repeating: "a", count: 81) + ":in", "abcdef1\u{00E9}:in"] {
            #expect(MarksStore.split(bad) == nil, "\(bad)")
        }
        #expect(MarksStore.key("abcdef12", .message) == "abcdef12:in" && MarksStore.key("abcdef12", .reply) == "abcdef12:reply")
        #expect(MarkPart.message.name == "message" && MarkPart.reply.name == "reply")
        #expect(MarksStore.validConv("conv_1-x") && !MarksStore.validConv("") && !MarksStore.validConv("a b") && !MarksStore.validConv(String(repeating: "a", count: 65)))
    }

    @Test func theKeysOfTheTurnsAreWhatTheTextIsBuiltWith() {
        var s = MarksStore()
        s.pins = [Mark(key: "aaaaaaaa1:reply", conv: "c", at: 1, stamp: 2), Mark(key: "bbbbbbbb2:in", conv: "c", at: 1, stamp: 2)]
        s.hidden = [Mark(key: "aaaaaaaa1:in", conv: "c", at: 1, stamp: 2)]
        s.queues = [QueueEntry(conv: "c", items: [QueueItem(key: "aaaaaaaa1:reply", at: 1, queued: 2)])]
        #expect(s.keys(showHidden: false) == ["aaaaaaaa1": ["pinned:reply", "hidden:in", "queued:reply", "queuepos:1of1"], "bbbbbbbb2": ["pinned:in"]])
        #expect(s.keys(showHidden: true)["aaaaaaaa1"] == ["pinned:reply", "hiddenshown:in", "queued:reply", "queuepos:1of1"])
        #expect(MarksStore().keys(showHidden: false).isEmpty)
        #expect(s.isHidden(uid: "aaaaaaaa1", part: .message) && !s.isHidden(uid: "aaaaaaaa1", part: .reply) && s.isPinned("bbbbbbbb2:in") && !s.isPinned("bbbbbbbb2:reply"))
    }

    @Test func aConversationsMarksAreThoseKeptUnderAnyOfItsSessionIds() {
        var s = MarksStore()
        s.pins = [Mark(key: "aaaaaaaa1:in", conv: "new", at: 1), Mark(key: "bbbbbbbb2:in", conv: "old", at: 1), Mark(key: "cccccccc3:in", conv: "other", at: 1)]
        #expect(s.pins(in: ["new", "old"]).map(\.key) == ["aaaaaaaa1:in", "bbbbbbbb2:in"])
        #expect(s.keys(showHidden: false, in: ["new"]) == ["aaaaaaaa1": ["pinned:in"]] && s.keys(showHidden: false, in: []).isEmpty && s.keys(showHidden: false).count == 3)
        s.queues = [QueueEntry(conv: "old", items: [QueueItem(key: "aaaaaaaa1:reply", at: 50, queued: 9), QueueItem(key: "bbbbbbbb2:reply", at: 10, queued: 9)]),
                    QueueEntry(conv: "new", items: [QueueItem(key: "aaaaaaaa1:reply", at: 50, queued: 5)]), QueueEntry(conv: "other", items: [QueueItem(key: "cccccccc3:reply", at: 1, queued: 1)])]
        // Oldest reply first, each key once with its oldest stamp, another conversation's left out.
        #expect(s.queue(in: ["new", "old"]) == [QueueItem(key: "bbbbbbbb2:reply", at: 10, queued: 9), QueueItem(key: "aaaaaaaa1:reply", at: 50, queued: 5)])
    }

    // MARK: Reading an answer

    @Test func anAnswerIsReadAndWhatTheStoreWouldNotHoldIsLeftOut() {
        let good: [String: Any] = ["key": "aaaaaaaa1:reply", "conv": "c1", "at": 5.5, "pinned": 9]
        let odd: [[String: Any]] = [good, ["key": "bad", "conv": "c1", "at": 1, "pinned": 1], ["key": "bbbbbbbb2:in", "conv": "bad conv", "at": 1, "pinned": 1], ["key": "cccccccc3:in", "conv": "c1", "at": "x", "pinned": 1],
                                    ["key": "dddddddd4:in", "conv": "c1", "at": 1, "pinned": 1, "description": "two\nlines"], ["key": "eeeeeeee5:in", "conv": "c1", "at": 1, "pinned": 1, "description": "A label"]]
        guard case .marks(let rev, let list)? = MarksStore.answer(.pin, data(["status": "ok", "rev": 4, "pins": odd])) else { Issue.record("no list"); return }
        #expect(rev == 4 && list.map(\.key) == ["aaaaaaaa1:reply", "eeeeeeee5:in"] && list[0].at == 5.5 && list[1].description == "A label" && list[0].description == nil)
        #expect(list[0].uid == "aaaaaaaa1" && list[0].part == .reply)
        // Not a list of that store: an error body, a missing revision, the wrong list, not JSON.
        #expect(MarksStore.answer(.pin, data(["status": "error", "code": "x", "message": "no"])) == nil)
        #expect(MarksStore.answer(.pin, data(["status": "ok", "pins": []])) == nil)
        #expect(MarksStore.answer(.pin, data(["status": "ok", "rev": 1, "hidden": []])) == nil)
        #expect(MarksStore.answer(.hide, data(["status": "ok", "rev": -3, "hidden": []])) == nil)
        #expect(MarksStore.answer(.queue, Data("<html>".utf8)) == nil)
        #expect(MarksStore.answer(.queue, data(["status": "ok", "rev": 2, "queues": [["conv": "c1", "items": [["key": "aaaaaaaa1:reply", "at": 1, "queued": 2], ["key": "aaaaaaaa1:in", "at": 1, "queued": 2]], "at": 7]]])) == .queues(rev: 2, [QueueEntry(conv: "c1", items: [QueueItem(key: "aaaaaaaa1:reply", at: 1, queued: 2)], at: 7)]))
        #expect(MarksStore.queueItems(data(["removed": ["key": "aaaaaaaa1:reply", "at": 1, "queued": 2]]), field: "removed") == [QueueItem(key: "aaaaaaaa1:reply", at: 1, queued: 2)])
        #expect(MarksStore.queueItems(data(["cleared": [["key": "aaaaaaaa1:reply", "at": 1, "queued": 2], ["key": "x", "at": 1, "queued": 2]]]), field: "cleared").count == 1)
        #expect(MarksStore.queueItems(data([:]), field: "removed").isEmpty)
    }

    @Test func applyingAnAnswerSaysWhetherTheListChanged() {
        var s = MarksStore()
        let list = [Mark(key: "aaaaaaaa1:in", conv: "c", at: 1, stamp: 2)]
        let first = s.apply(.marks(rev: 0, []), kind: .pin)
        let again = s.apply(.marks(rev: 0, []), kind: .pin)
        #expect(first, "the first read takes the revision, even of an empty list")
        #expect(!again)
        let added = s.apply(.marks(rev: 1, list), kind: .pin)
        #expect(added && s.pins == list && s.pinsRev == 1 && s.hiddenRev == -1)
        let lost = s.apply(.marks(rev: 0, []), kind: .pin)
        #expect(lost, "a reader that lost its file starts again at 0, and a read is taken")
        let hid = s.apply(.marks(rev: 3, list), kind: .hide)
        #expect(hid && s.hidden == list && s.hiddenRev == 3 && s.pins.isEmpty)
        let queued = s.apply(.queues(rev: 2, [QueueEntry(conv: "c", items: [])]), kind: .queue)
        #expect(queued && s.queueRev == 2)
    }

    // MARK: A pin's one line

    @Test func aPinsDefaultLineSkipsGreetingsAndMarkdown() {
        #expect(MarksStore.defaultDescription("Hello,\nThe launch checklist is ready.") == "The launch checklist is ready.")
        #expect(MarksStore.defaultDescription("Good morning!\n\n## **Plan** for `today`\nmore") == "Plan for today")
        #expect(MarksStore.defaultDescription("- [ ] first item\n- second") == "[ ] first item")
        #expect(MarksStore.defaultDescription("> quoted line") == "quoted line")
        #expect(MarksStore.defaultDescription("1. numbered line") == "numbered line")
        #expect(MarksStore.defaultDescription("Hi\nhey!\nDear,") == "(no text)")
        #expect(MarksStore.defaultDescription("") == "(no text)" && MarksStore.defaultDescription("  \n\t\n") == "(no text)")
        #expect(MarksStore.defaultDescription("Hello there, everyone") == "Hello there, everyone", "a line that only starts with a greeting says something")
    }

    @Test func theOwnersLabelOverridesTheLineAndALongLineIsCut() {
        let text = "Hello,\nThe launch checklist is ready."
        #expect(MarksStore.description(of: nil, text: text) == "The launch checklist is ready.")
        #expect(MarksStore.description(of: Mark(key: "k", conv: "c", at: 0, description: "  What the checklist covers "), text: text) == "What the checklist covers")
        #expect(MarksStore.description(of: Mark(key: "k", conv: "c", at: 0, description: ""), text: text) == "The launch checklist is ready.")
        let cut = MarksStore.description(of: nil, text: String(repeating: "word ", count: 100))
        #expect(cut.count == 160 && cut.hasSuffix("\u{2026}"))
    }

    @Test func whatIsTypedBecomesOneLineOfAtMostEightyCharacters() {
        #expect(MarksStore.normalizedDescription("  Plan   for\tthe\nweek ") == "Plan for the week")
        #expect(MarksStore.normalizedDescription("") == "" && MarksStore.normalizedDescription(" \n ") == "")
        #expect(MarksStore.normalizedDescription(String(repeating: "x", count: 81)).count == 80)
        #expect(MarksStore.normalizedDescription(String(repeating: "x", count: 80)).count == 80)
        // The store counts UTF-16 units: 41 emoji are 82 units and are cut to 40.
        let emoji = MarksStore.normalizedDescription(String(repeating: "\u{1F600}", count: 41))
        #expect(emoji.count == 40 && MarksStore.units(emoji) == 80)
        // The cut never leaves a trailing space.
        #expect(!MarksStore.normalizedDescription(String(repeating: "word ", count: 30)).hasSuffix(" "))
    }

    @Test func aQueueSnippetIsTheFirstTwoLinesThatSaySomething() {
        #expect(MarksStore.snippet("## Heading\n\n- **Bold** point `code`\n- third line") == "Heading \u{00B7} Bold point code")
        #expect(MarksStore.snippet("") == "(no text)" && MarksStore.snippet("   \n\n") == "(no text)")
        let long = MarksStore.snippet(String(repeating: "word ", count: 100))
        #expect(long.count == 160 && long.hasSuffix("\u{2026}"))
    }

    // MARK: The bodies of the changes

    @Test func theBodiesAreExactlyWhatTheStoresTake() {
        #expect(MarksStore.pinBody(key: "k:in", conv: "c", at: 5) as NSDictionary == ["op": "pin", "key": "k:in", "conv": "c", "at": 5] as NSDictionary)
        #expect(MarksStore.describeBody(key: "k", description: " a  b ") as NSDictionary == ["op": "describe", "key": "k", "description": "a b"] as NSDictionary)
        #expect(MarksStore.unpinBody(key: "k") as NSDictionary == ["op": "unpin", "key": "k"] as NSDictionary)
        #expect(MarksStore.hideBody(key: "k", conv: "c", at: 5) as NSDictionary == ["op": "hide", "key": "k", "conv": "c", "at": 5] as NSDictionary)
        #expect(MarksStore.unhideBody(key: "k") as NSDictionary == ["op": "unhide", "key": "k"] as NSDictionary)
        #expect(MarksStore.queueAddBody(conv: "c", ids: ["c", "d"], key: "k", at: 5) as NSDictionary == ["op": "add", "conv": "c", "ids": ["c", "d"], "key": "k", "at": 5] as NSDictionary)
        #expect(MarksStore.queueRemoveBody(conv: "c", ids: ["c"], key: "k") as NSDictionary == ["op": "remove", "conv": "c", "ids": ["c"], "key": "k"] as NSDictionary)
        #expect(MarksStore.queueClearBody(conv: "c", ids: ["c"]) as NSDictionary == ["op": "clear", "conv": "c", "ids": ["c"]] as NSDictionary)
        let restore = MarksStore.queueRestoreBody(conv: "c", ids: ["c"], items: [QueueItem(key: "k:reply", at: 1, queued: 2)])
        #expect(restore as NSDictionary == ["op": "restore", "conv": "c", "ids": ["c"], "items": [["key": "k:reply", "at": 1, "queued": 2]]] as NSDictionary)
    }

    // MARK: Marks of another machine

    @Test func aChangeOfAFarConversationNamesItsMachineAndTheQueueStaysHere() {
        #expect(MarksStore.pinBody(key: "k:in", conv: "c", at: 5, machine: "sigma") as NSDictionary == ["op": "pin", "key": "k:in", "conv": "c", "at": 5, "machine": "sigma"] as NSDictionary)
        #expect(MarksStore.describeBody(key: "k", description: "a", machine: "sigma") as NSDictionary == ["op": "describe", "key": "k", "description": "a", "machine": "sigma"] as NSDictionary)
        #expect(MarksStore.unpinBody(key: "k", machine: "sigma") as NSDictionary == ["op": "unpin", "key": "k", "machine": "sigma"] as NSDictionary)
        #expect(MarksStore.hideBody(key: "k", conv: "c", at: 5, machine: "sigma") as NSDictionary == ["op": "hide", "key": "k", "conv": "c", "at": 5, "machine": "sigma"] as NSDictionary)
        #expect(MarksStore.unhideBody(key: "k", machine: "sigma") as NSDictionary == ["op": "unhide", "key": "k", "machine": "sigma"] as NSDictionary)
        #expect(MarkKind.pin.keptOn("sigma") == "sigma" && MarkKind.hide.keptOn("sigma") == "sigma" && MarkKind.queue.keptOn("sigma") == nil)
        #expect(MarkKind.allCases.allSatisfy { $0.keptOn(nil) == nil })
    }

    @Test func aMarkSaysWhichMachineKeepsIt() {
        let item: [String: Any] = ["key": Self.a + ":reply", "conv": "c", "at": 5, "pinned": 6]
        var far = item; far["machine"] = "sigma"
        var odd = item; odd["machine"] = "../x"
        var wrong = item; wrong["machine"] = 7
        let answer = MarksStore.answer(.pin, data(["status": "ok", "rev": 1, "pins": [item, far, odd, wrong]]))
        #expect(answer == .marks(rev: 1, [Mark(key: Self.a + ":reply", conv: "c", at: 5, stamp: 6), Mark(key: Self.a + ":reply", conv: "c", at: 5, stamp: 6, machine: "sigma")]),
                "an item that names no real machine is left out, not taken for this Mac's")
    }
}
