import Testing
import Foundation
@testable import ConnReader

// Slice P0's seams (the planning notes): the Turn fields later slices read, the per-turn action and button lists, the
// model's key providers and conversation list, and the fixture registry. Nothing here changes what the reader shows.

@Suite("Native reader: the fields later slices read") struct TurnFieldTests {
    func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    func turns(_ exchanges: [[String: Any]], extra: [String: Any] = [:]) throws -> [Turn] {
        try LiveConversation.decode(json(["id": "x", "exchanges": exchanges].merging(extra) { $1 })).turns
    }

    static let fullTurn: [String: Any] = [
        "uid": "a", "reply": "see E1", "source": "firstmate", "folded": true, "ask_lines": [0, 4, 9],
        "sheet": "abcd1234:1797000000", "sheet_cards": [["key": "E1", "q": "Which one?", "rec": "the first"], ["key": "E2", "q": "And then?"]], "sheet_count": 12,
        "key_links": ["E1": "t0", "E2": "t1"], "tags": [["task-a", "ask+mention"], ["task-b", ["owner", "pin"]]], "tag_row": "upkeep", "mk": "abcd1234",
        "documents": ["d1", "d9"], "input_documents": ["d2"],
    ]
    static let side: [String: Any] = [
        "documents": ["d1": ["id": "d1", "name": "plan.md", "path": "/w/plan.md", "dir": "/w", "mention": "plan.md", "kind": "", "size": 120, "mtime": 5.5, "lazy": true, "text": "never read"],
                      "d2": ["name": "pic.png", "path": "/w/pic.png", "dir": "/w", "kind": "image", "size": "40"]],
        "leader": ["dir": "/home/data", "board": "http://x/", "tasks": ["task-a": ["title": "First task", "state": "In flight"], "task-b": ["state": "Done"]]],
    ]

    @Test func aTurnDecodesEveryFieldAndItsSideData() throws {
        let t = try turns([Self.fullTurn], extra: Self.side)[0]
        #expect(t.source == "firstmate" && t.folded && t.askLines == [0, 4, 9])
        #expect(t.sheet == "abcd1234:1797000000" && t.sheetCount == 12)
        #expect(t.sheetCards == [SheetCard(key: "E1", question: "Which one?", recommended: "the first"), SheetCard(key: "E2", question: "And then?")])
        #expect(t.keyLinks == ["E1": "t0", "E2": "t1"] && t.tagRow == "upkeep" && t.mark == "abcd1234")
        // A task's title comes from the leader record; a reasons string splits at "+", a list stays a list.
        #expect(t.tags == [TaskTag(id: "task-a", title: "First task", reasons: ["ask", "mention"]), TaskTag(id: "task-b", title: "", reasons: ["owner", "pin"])])
        // A file the turn names that the object does not list is left out; the key of the map names a record with no id.
        #expect(t.documents == [DocumentRef(id: "d1", name: "plan.md", path: "/w/plan.md", dir: "/w", mention: "plan.md", kind: "", size: 120, mtime: 5.5)])
        #expect(t.inputDocuments == [DocumentRef(id: "d2", name: "pic.png", path: "/w/pic.png", dir: "/w", kind: "image", size: 40)])
        let c = try LiveConversation.decode(json(["id": "x", "exchanges": [Self.fullTurn]].merging(Self.side) { $1 }))
        #expect(c.documents.keys.sorted() == ["d1", "d2"] && c.leader?.tasks["task-a"] == Leader.Task(title: "First task", state: "In flight") && c.leader?.dir == "/home/data")
    }

    @Test func anOldTurnDecodesWithDefaults() throws {
        let t = try turns([["uid": "a", "input": "hi", "reply": "ok"]])[0]
        #expect(t == Turn(uid: "a", message: "hi", reply: "ok"))
        #expect(t.source == "" && !t.folded && t.askLines.isEmpty && t.sheet == "" && t.sheetCards.isEmpty && t.sheetCount == 0 && t.keyLinks.isEmpty)
        #expect(t.tags.isEmpty && t.tagRow == "" && t.mark == "" && t.documents.isEmpty && t.inputDocuments.isEmpty)
        let c = try LiveConversation.decode(json(["id": "x", "exchanges": [["uid": "a"]]]))
        #expect(c.documents.isEmpty && c.leader == nil)
    }

    @Test func aFieldOfTheWrongTypeNeverCostsTheTurn() throws {
        let odd: [[String: Any]] = [
            ["uid": "a", "tags": ["not": "an array"], "ask_lines": ["x", 2, ["y"], 3.0, -1], "sheet_cards": [["key": "E1"], ["q": "no key"], "a string", ["key": ["no": "string"]]], "key_links": "no",
             "documents": 5, "input_documents": [["a": 1], "d1"], "sheet_count": "many", "folded": "yes", "source": ["a"], "mk": 7, "tag_row": [1]],
            ["uid": "b", "tags": [["only-an-id"], [], 5, ["t", 9]], "sheet": ["no"]],
        ]
        let out = try turns(odd, extra: ["documents": "not a map", "leader": ["tasks": "no"]])
        #expect(out.map(\.uid) == ["a", "b"])
        // Elements that are not a number are dropped; a negative line is no line.
        #expect(out[0].askLines == [2, 3] && out[0].tags.isEmpty && out[0].keyLinks.isEmpty && out[0].documents.isEmpty && out[0].sheetCount == 0 && !out[0].folded)
        // A card with no question keeps its key and an empty question; a card with no key is no card.
        #expect(out[0].sheetCards == [SheetCard(key: "E1")] && out[0].mark == "7" && out[0].source == "" && out[0].tagRow == "")
        #expect(out[1].tags == [TaskTag(id: "only-an-id"), TaskTag(id: "t", reasons: [])] && out[1].sheet == "")
    }

    @Test func theHashMovesWithEachNewField() {
        let base = Turn(uid: "u", message: "m", reply: "r")
        let doc = DocumentRef(id: "d", name: "n", path: "/p", dir: "/", mention: "n", kind: "")
        let variants = [Turn(uid: "u", message: "m", reply: "r", source: "wake"), Turn(uid: "u", message: "m", reply: "r", folded: true),
                        Turn(uid: "u", message: "m", reply: "r", askLines: [1]), Turn(uid: "u", message: "m", reply: "r", sheet: "s:1"),
                        Turn(uid: "u", message: "m", reply: "r", sheetCards: [SheetCard(key: "E1")]), Turn(uid: "u", message: "m", reply: "r", sheetCards: [SheetCard(key: "E1", question: "q")]),
                        Turn(uid: "u", message: "m", reply: "r", sheetCards: [SheetCard(key: "E1", recommended: "x")]), Turn(uid: "u", message: "m", reply: "r", sheetCount: 3),
                        Turn(uid: "u", message: "m", reply: "r", keyLinks: ["E1": "t"]), Turn(uid: "u", message: "m", reply: "r", keyLinks: ["E1": "u"]),
                        Turn(uid: "u", message: "m", reply: "r", tags: [TaskTag(id: "a")]), Turn(uid: "u", message: "m", reply: "r", tags: [TaskTag(id: "a", title: "T")]),
                        Turn(uid: "u", message: "m", reply: "r", tags: [TaskTag(id: "a", reasons: ["pin"])]), Turn(uid: "u", message: "m", reply: "r", tagRow: "none"),
                        Turn(uid: "u", message: "m", reply: "r", mark: "m"), Turn(uid: "u", message: "m", reply: "r", documents: [doc]), Turn(uid: "u", message: "m", reply: "r", inputDocuments: [doc])]
        for v in variants { #expect(v.hash != base.hash) }
        #expect(Set(variants.map(\.hash)).count == variants.count, "no two variants share a hash")
        // The files named by the same fields in a different map order hash the same; a file's size and time, and a task's state, are not text.
        let moved = DocumentRef(id: "d", name: "n", path: "/p", dir: "/", mention: "n", kind: "", size: 99, mtime: 7)
        #expect(Turn(uid: "u", message: "m", reply: "r", documents: [doc]).hash == Turn(uid: "u", message: "m", reply: "r", documents: [moved]).hash)
        #expect(Turn(uid: "u", message: "m", reply: "r", keyLinks: ["A": "1", "B": "2"]).hash == Turn(uid: "u", message: "m", reply: "r", keyLinks: ["B": "2", "A": "1"]).hash)
    }

    @Test func theTextVersionMovedSoOldCachedTurnsAreBuiltOnce() {
        // Every slice that changes built text raises the number (`l2c-<n>`) and adds its id (`l2c-4+c5`): the test names the family and that it moved past
        // the first value, not a number that each of them would have to change.
        #expect(TurnTextMaker.version.hasPrefix("l2c-") && TurnTextMaker.version != "l2c-1")
        #expect(TurnTextMaker.version != "l2c-2", "turns cached under the base's version, before the Reply button, must not match")
        // A turn as the builder before slice C3 cached it: version "l2c-4+c5+d1" (the version on main before the slice), so no mark buttons.
        let t = Turn(uid: "aaaaaaaa1", who: "You", at: 1_797_000_000, message: "hello", reply: "an answer", replyAt: 1_797_000_100)
        var old = TurnTextMaker.make(t, buttons: [])
        old.hash = t.hash(version: "l2c-4+c5+d1")
        let (built, stats) = TurnBuild.build([t], cached: [t.uid: old], parallel: false)
        #expect(stats.built == 1 && stats.cached == 0, "a turn the old builder cached is built again")
        #expect(!old.text.contains("Pin") && built[0].text.contains("Pin"), "and now carries its mark buttons")
        let again = TurnBuild.build([t], cached: [t.uid: built[0]], parallel: false).1
        #expect(again.built == 0 && again.cached == 1, "once: the turn built now is taken from the cache next time")
    }
}

@Suite("Native reader: per-turn buttons and actions") struct TurnButtonTests {
    func parse(_ s: String) -> ReaderAction? { URL(string: s).flatMap(ReaderAction.init) }
    static let turn = Turn(uid: "t1", who: "You", at: 1_797_000_000, message: "hello", reply: "an answer", replyAt: 1_797_000_100)

    @Test func aTurnActionReadsBackExactly() {
        #expect(ReaderAction.turn("pin", nil).link == "conn-reader:turn?a=pin")
        #expect(ReaderAction.turn("pin", "t:1_a.b-c").link == "conn-reader:turn?a=pin&v=t:1_a.b-c")
        for (n, v) in [("pin", nil), ("a", nil), ("ask-about-this", "x"), ("sheet", "abcd1234:1797000000"), ("x1", String(repeating: "z", count: 128))] as [(String, String?)] {
            #expect(parse(ReaderAction.turn(n, v).link) == .turn(n, v), "\(n) \(v ?? "-")")
        }
    }

    @Test func aLinkThatIsNotAWellFormedTurnActionIsNothing() {
        for bad in ["conn-reader:turn", "conn-reader:turn?a=", "conn-reader:turn?a=Pin", "conn-reader:turn?a=1pin", "conn-reader:turn?a=pin/x", "conn-reader:turn?a=a.b", "conn-reader:turn?a=pin%20x",
                    "conn-reader:turn?a=" + String(repeating: "a", count: 25), "conn-reader:turn?a=pin&v=", "conn-reader:turn?a=pin&v=a%20b", "conn-reader:turn?a=pin&v=a/b", "conn-reader:turn?a=pin&v=a%00b",
                    "conn-reader:turn?a=pin&v=" + String(repeating: "a", count: 129), "conn-reader:turn?a=pin&a=pin", "conn-reader:turn?a=pin&w=1", "conn-reader:turn?v=1&a=pin", "conn-reader:turn?v=1",
                    "conn-reader:turn?a=pin&v=1&x=2", "conn-reader:turn?a=pin#frag", "conn-reader://host/turn?a=pin", "conn-reader:turn?k=pin", "other:turn?a=pin",
                    // The name of a fold's action is no turn action: those links keep their own readers.
                    "conn-reader:toggle?a=pin", "conn-reader:copy?a=pin"] {
            #expect(parse(bad) == nil, "\(bad)")
        }
        #expect(parse(ReaderAction.turn("toggle", "reply").link) == .turn("toggle", "reply"), "a button may be called toggle: it is still read as a turn action")
        #expect(parse("conn-reader:toggle?k=reply") == .toggle("reply"))
    }

    @Test func aTurnWhoseIdTheStoresDoNotTakeHasNoMarkButtonsAndItsTextIsWhatItWas() {
        // The list in the page's order (slice Q3): C3's Queue, then Pin and Hide (the message's, then the reply's), D1's Reply, Q9's Sheet, C4's Answer sheet (its own button, not a pill).
        #expect(TurnButtons.all.map(\.name) == ["queue", "pin", "hide", "pin", "hide", "reply", "flag-sheet"] + TurnButton.sheet.map(\.name))
        #expect(!TurnButton.sheet.contains { $0.shows(Self.turn) }, "the turn has no sheet: the Answer sheet link is not for it")
        // Slice C3's buttons (pin, hide, queue) belong to a turn whose id the reader's stores accept; "t1" is not one, so only D1's Reply is drawn.
        let plain = TurnTextMaker.make(Self.turn, buttons: [])
        #expect(plain.links.isEmpty && !plain.text.contains("Pin"))
        // Slice D1's list: Reply, on a turn that has a reply. A slice that adds a button changes this line.
        #expect(TurnTextMaker.make(Self.turn).links == ["conn-reader:turn?a=reply"])
    }

    @Test func aMessageButtonEndsTheHeaderLineAndAReplyButtonEndsTheReplyLine() {
        let list = [TurnButton(name: "pin", part: .message, label: { $0.contains("pinned:message") ? "Unpin" : "Pin" }),
                    TurnButton(name: "hide", arg: "reply", part: .reply, label: { _ in "Hide" }),
                    TurnButton(name: "queue", part: .reply, label: { _ in "Read later" }, shows: { !$0.reply.isEmpty && $0.who != "Wake" })]
        let t = TurnTextMaker.make(Self.turn, buttons: list)
        let lines = t.text.spaced.components(separatedBy: "\n")
        #expect(lines[0].hasPrefix("You  ") && lines[0].hasSuffix(" Pin"), "\(lines[0])")
        #expect(lines[2].hasSuffix(" Hide Read later") && !lines[2].hasPrefix("Reply"), "\(lines[2])")
        #expect(t.links == ["conn-reader:turn?a=pin", "conn-reader:turn?a=hide&v=reply", "conn-reader:turn?a=queue"])
        // The label is a function of the open keys, and `shows` takes a button away for a turn.
        #expect(TurnTextMaker.make(Self.turn, open: ["pinned:message"], buttons: list).text.spaced.components(separatedBy: "\n")[0].hasSuffix(" Unpin"))
        let wake = Turn(uid: "w", who: "Wake", at: 1_797_000_000, reply: "x", replyAt: 1_797_000_100)
        #expect(!TurnTextMaker.make(wake, buttons: list).text.contains("Read later"))
        #expect(TurnTextMaker.make(wake, buttons: [TurnButton(name: "never", part: .message, label: { _ in "Never" }, shows: { _ in false })]).links.isEmpty)
        // A button that would make a link the reader cannot read back, or has no label, is not drawn.
        let bad = [TurnButton(name: "Bad Name", part: .message, label: { _ in "Bad" }), TurnButton(name: "empty", part: .message, label: { _ in "" })]
        #expect(TurnTextMaker.make(Self.turn, buttons: bad).links.isEmpty)
    }
}

@Suite("Native reader: the model's seams", .serialized) @MainActor struct ModelSeamTests {
    func folder(_ convs: [FakeReaderData.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-seams-\(UUID().uuidString)")
        try FakeReaderData.write(convs, to: dir)
        return dir
    }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func ready(_ id: String, turns: Int = 6) async throws -> ReaderModel {
        let dir = try folder([.init(id: id, pane: "pane", exchanges: FakeReaderData.exchanges(id: id, turns: turns, seed: 3)), .init(id: id + "-b", pane: "other", exchanges: FakeReaderData.exchanges(id: id + "-b", turns: 2, seed: 4))])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: id)
        try await until { m.phase == .ready && m.whole }
        return m
    }

    @Test func aClickOnAButtonReachesItsHandlerWithTheTurnAndItsPlace() async throws {
        let m = try await ready("seam")
        var got: [TurnAction] = []
        m.register(turnAction: "pin") { got.append($0) }
        // Put a turn with a button in the text, as a slice's list would.
        let button = TurnButton(name: "pin", arg: "x", part: .message, label: { _ in "Pin" })
        let uids = m.controller.uids
        let built = uids.map { TurnTextMaker.make(Turn(uid: $0, at: 1_797_000_000, message: "m \($0)"), buttons: [button]) }
        m.controller.install(built)
        let link = "conn-reader:turn?a=pin&v=x"
        for (i, uid) in uids.enumerated() where i == 2 || i == 5 {
            let at = try #require(m.controller.offset(ofLink: link, inTurn: uid))
            #expect(m.controller.activate(link: link, atOffset: at))
        }
        #expect(got == [TurnAction(name: "pin", arg: "x", uid: uids[2], index: 2), TurnAction(name: "pin", arg: "x", uid: uids[5], index: 5)])
        // A name nobody registered does nothing, and is still the reader's own link (the system is never handed it).
        #expect(m.controller.activate(link: "conn-reader:turn?a=unknown", atOffset: 0) && got.count == 2)
        // A hostile link is nothing at all: the system's, not ours, and no handler runs.
        for bad in ["conn-reader:turn?a=pin&v=a%20b", "conn-reader:turn?a=Pin", "conn-reader:turn?a=pin&a=pin"] { #expect(!m.controller.activate(link: bad, atOffset: 0), "\(bad)") }
        #expect(got.count == 2)
        // A fold is still a fold.
        var folds: [(String, Int)] = []
        m.controller.onToggle = { folds.append(($0, $1)) }
        #expect(m.controller.activate(link: "conn-reader:toggle?k=reply", atOffset: 0) && folds.count == 1 && folds[0].0 == "reply")
    }

    @Test func aKeyProviderAddsItsKeysToWhatATurnIsBuiltWith() async throws {
        let m = try await ready("keys")
        let uid = m.controller.uids[1]
        #expect(m.open.isEmpty && m.openKeys(of: uid).isEmpty, "no provider: the open keys are the folds, and none is open")
        var calls: [String] = []
        m.register(keyProvider: { id in calls.append(id); return [uid: ["pinned:message"], "gone": []] })
        m.register(keyProvider: { _ in [uid: ["task:a"], m.controller.uids[3]: ["queued:reply"]] })
        #expect(m.open[uid] == ["pinned:message", "task:a"] && m.open[m.controller.uids[3]] == ["queued:reply"] && m.open["gone"] == nil)
        #expect(calls.last == m.entry?.id)
        // Folds and provider keys are one set, and a build that used none is built again with them.
        m.toggle("reply", atTurn: 1)
        #expect(m.openKeys(of: uid) == ["reply", "pinned:message", "task:a"])
        m.toggle("reply", atTurn: 1)
        #expect(m.openKeys(of: uid) == ["pinned:message", "task:a"])
        let turns = m.controller.uids.map { Turn(uid: $0) }
        let old = turns.map { TurnTextMaker.make($0) }
        let fixed = try #require(m.rebuilt(old, from: turns, used: [:]))
        #expect(fixed.count == old.count && fixed[1].opened && !fixed[0].opened && fixed[3].opened)
        // No provider for another conversation: the keys follow the conversation on screen.
        m.show(session: "keys-b")
        try await until { m.entry?.id == "keys-b" && m.phase == .ready }
        #expect(calls.last == "keys-b")
    }

    @Test func theModelKeepsTheIndexAndAnswersNothingHiddenUntilToldTo() async throws {
        let m = try await ready("index")
        #expect(m.conversations.map(\.id) == ["index", "index-b"] && m.conversations[1].pane == "other")
        #expect(!m.isHidden("any", "reply"))
        m.isHidden = { uid, part in uid == "t" && part == "reply" }
        #expect(m.isHidden("t", "reply") && !m.isHidden("t", "message"))
    }
}

@Suite("Native reader: the fixture registry") struct FixtureRegistryTests {
    /// Every file below a folder, by its name below it, as the JSON it holds. The order a dictionary writes its keys in is per dictionary and
    /// the stamps are a hash of those bytes, so two writes of the same data are the same JSON but not the same bytes: stamps are left out.
    func files(_ dir: URL) throws -> [String: NSObject] {
        func plain(_ o: Any) -> Any {
            if let d = o as? [String: Any] { return d.reduce(into: [String: Any]()) { $0[$1.key] = $1.key == "stamp" ? "" : plain($1.value) } }
            if let a = o as? [Any] { return a.map(plain) }
            return o
        }
        var out: [String: NSObject] = [:]
        let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let url as URL in en where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            // The name below the folder (the folder's own path can differ in a symbolic link, such as /var and /private/var).
            let parts = url.pathComponents
            guard let at = parts.lastIndex(of: dir.lastPathComponent) else { continue }
            out[parts[(at + 1)...].joined(separator: "/")] = plain(try JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? NSObject
        }
        return out
    }

    @Test func theRegistryWritesWhatTheFixtureWroteBeforeItHadOne() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-registry-\(UUID().uuidString)")
        let a = base.appendingPathComponent("registry"), b = base.appendingPathComponent("legacy")
        try FakeReaderData.writeFixture(to: a)
        let s = FakeReaderData.fixtureSessions
        try FakeReaderData.write([.init(id: s[0], pane: "Shapes", exchanges: FakeReaderData.fixtureExchanges(id: s[0])),
                                  .init(id: s[1], pane: "Two hundred turns", exchanges: FakeReaderData.exchanges(id: s[1], turns: 200, seed: 11)),
                                  .init(id: FakeReaderData.chromeSession, pane: "Turn chrome", exchanges: FakeReaderData.chromeExchanges(id: FakeReaderData.chromeSession), outputs: FakeReaderData.chromeOutputs(id: FakeReaderData.chromeSession))], to: b)
        let fa = try files(a), fb = try files(b)
        // A slice that adds a conversation to the registry adds its files and its entry in the index: the three the fixture had are what is compared.
        #expect(Set(fb.keys).isSubset(of: Set(fa.keys)) && fb.count >= 5, "\(fa.keys.sorted())")
        for (name, value) in fb where name != "index.json" { #expect(value.isEqual(fa[name]), "\(name)") }
        let listed = { (f: [String: NSObject]) -> [NSDictionary] in ((f["index.json"] as? NSDictionary)?["conversations"] as? [NSDictionary]) ?? [] }
        #expect(Array(listed(fa).prefix(3)) == listed(fb), "the index lists the three first, in order")
        #expect(FakeReaderData.fixtureConversations.prefix(3).map { $0().id } == [s[0], s[1], FakeReaderData.chromeSession])
        let ids = FakeReaderData.fixtureConversations.map { $0().id }
        #expect(listed(fa).count == ids.count && ids.contains(FakeReaderData.marksSession) && ids.contains(FakeReaderData.filesSession) && ids.contains(FakeReaderData.asksBoxSession)
                && ids.contains(FakeReaderData.linksSession) && ids.contains(FakeReaderData.linksTarget))
    }
}
