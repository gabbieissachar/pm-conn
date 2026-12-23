import Testing
import Foundation
@testable import ConnReader

/// The reader's files as the native reader decodes them (setup/transcript-reader/README.md, "What a build writes"), on made-up objects.
@Suite("Native reader: the reader's files") struct LiveDecodeTests {
    func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }

    @Test func aWholeObjectDecodesToTurns() throws {
        let c = try LiveConversation.decode(json(["id": "abc", "exchanges": [
            ["uid": "t1", "label": "You", "input": "hi", "at": 10.0, "reply": "**ok**", "reply_at": 20.0, "steps": [["k": "ran"], ["k": "read"]], "narration": ["looking"], "verdict": "needs-you", "ask_state": "open"],
            ["uid": "t2", "input": "next"],
        ]]))
        #expect(c.id == "abc" && c.turns.count == 2 && c.isWhole)
        #expect(c.turns[0] == Turn(uid: "t1", who: "You", at: 10, message: "hi", reply: "**ok**", replyAt: 20, stepKinds: ["ran", "read"], notes: ["looking"], verdict: "needs-you", askState: "open"))
        #expect(c.turns[1].who == "You" && c.turns[1].reply == "" && c.turns[1].needsYou == false)
    }

    @Test func aNewestObjectKeepsItsPlace() throws {
        let c = try LiveConversation.decode(json(["id": "abc", "from": 90, "total": 100, "exchanges": [["uid": "a"], ["input": "no uid"]], "earlier": [[:]]]))
        #expect(c.from == 90 && c.total == 100 && !c.isWhole)
        #expect(c.turns[1].uid == "turn-91")
    }

    @Test func oneBadTurnIsLeftOutAndUnknownFieldsAreIgnored() throws {
        let c = try LiveConversation.decode(json(["id": 7, "new_field": true, "exchanges": [["uid": "a", "at": "not a number"], ["uid": "b", "extra": [1, 2]]]]))
        #expect(c.id == "7" && c.turns.map(\.uid) == ["b"])
    }

    @Test func theHeaderAndFoldFieldsAreDecoded() throws {
        let c = try LiveConversation.decode(json(["id": "x", "exchanges": [[
            "uid": "a", "reply": "one two three", "reply_words": 250, "verdict": "needs-you", "ask_state": "settled", "settled_by": "keyed", "quiet_by": "typed-only home",
            "answered_below": true, "typed": ["id": "r1"], "reminder_lines": [3, 5], "stopped": true, "tools": 4,
            "steps": [["k": "edited", "s": "Sources/A.swift", "p": "/p/A.swift", "f": false, "a": 3, "r": 1, "o": 2], ["k": "ran", "s": "make", "f": 1]]]]]))
        let t = c.turns[0]
        #expect(t.replyWords == 250 && t.verdict == "needs-you" && t.askState == "settled" && t.settledBy == "keyed" && t.quietBy == "typed-only home")
        #expect(t.answeredBelow && t.typedAsk && t.reminds && t.stopped && t.tools == 4 && !t.needsYou)
        #expect(t.steps == [TurnStep(kind: "edited", summary: "Sources/A.swift", path: "/p/A.swift", failed: false, added: 3, removed: 1, notesBefore: 2), TurnStep(kind: "ran", summary: "make", failed: true)])
    }

    @Test func aReplyNeedsYouByThePagesOwnRule() throws {
        func needs(_ fields: [String: Any]) throws -> Bool {
            try LiveConversation.decode(json(["id": "x", "exchanges": [["uid": "a"].merging(fields) { $1 }]])).turns[0].needsYou
        }
        #expect(try needs(["verdict": "needs-you"]), "no ask state: read as open")
        #expect(try needs(["verdict": "needs-you", "ask_state": "open"]))
        #expect(try !needs(["verdict": "needs-you", "ask_state": "settled"]))
        #expect(try !needs(["verdict": "needs-you", "ask_state": "quiet"]))
        #expect(try !needs(["verdict": "none", "ask_state": "open"]), "an ask state counts only with a needs-you verdict")
        #expect(try !needs(["verdict": "no-action"]) && !needs([:]))
    }

    @Test func aFieldOfAnOddTypeNeverCostsTheTurn() throws {
        let c = try LiveConversation.decode(json(["id": "x", "exchanges": [[
            "uid": "a", "reply": "four words in here", "reply_words": "many", "verdict": ["needs-you"], "answered_below": "yes", "typed": NSNull(), "reminder_lines": "no", "stopped": [1], "tools": [], "narration": ["n"],
            "steps": [["k": "ran", "s": ["x"], "a": "lots", "o": -3], ["s": "no kind"], "not a step"]]]]))
        #expect(c.turns.count == 1)
        let t = c.turns[0]
        #expect(t.replyWords == 4, "counted when the object's own count is not a number")
        #expect(t.verdict == "" && !t.answeredBelow && !t.typedAsk && !t.reminds && !t.stopped && t.tools == 0)
        #expect(t.steps == [TurnStep(kind: "ran"), TurnStep(kind: "other", summary: "no kind")])
    }

    @Test func aNumericStringIsANumberAndAFlagMayBeANumber() throws {
        let t = try LiveConversation.decode(json(["id": "x", "exchanges": [["uid": "a", "reply_words": "120", "tools": 2.0, "stopped": 1, "steps": [["k": "edited", "f": 0, "a": "7"]]]]])).turns[0]
        #expect(t.replyWords == 120 && t.tools == 2 && t.stopped && t.steps == [TurnStep(kind: "edited", added: 7)])
    }

    @Test func aFileThatIsNotAConversationThrows() {
        #expect(throws: LiveConversation.DecodeError.notAnObject) { try LiveConversation.decode(Data("[1,2]".utf8)) }
        #expect(throws: LiveConversation.DecodeError.notAnObject) { try LiveConversation.decode(Data("{\"id\":\"x\"}".utf8)) }
        #expect(throws: LiveConversation.DecodeError.notAnObject) { try LiveConversation.decode(Data("{\"exchanges\":".utf8)) }
    }

    @Test func theIndexFindsAConversationByAnyOfItsSessionsOrTheirFirstEightCharacters() throws {
        let idx = try JSONDecoder().decode(LiveIndex.self, from: json(["as_of": 5, "conversations": [
            ["id": "11111111-aaaa", "ids": ["00000000-bbbb", "11111111-aaaa"], "object": "s/11111111-aaaa.json", "stamp": 42, "pane": "agent 1", "turns": 3,
             "newest": ["object": "n/11111111-aaaa.json", "stamp": "x", "from": 1]],
            ["object": "s/broken.json"],
        ]]))
        #expect(idx.asOf == 5 && idx.conversations.count == 1)
        let e = try #require(idx.entry(forSession: "00000000-bbbb"))
        #expect(e.stamp == "42" && e.pane == "agent 1" && e.newest?.from == 1)
        #expect(idx.entry(forSession: "11111111")?.id == "11111111-aaaa")
        #expect(idx.entry(forSession: "1111111") == nil)
        #expect(idx.entry(forSession: "") == nil)
    }

    @Test func thePaneLabelIsReadFromTheReadersRecordOrAString() throws {
        let idx = try JSONDecoder().decode(LiveIndex.self, from: json(["conversations": [
            ["id": "a", "object": "s/a.json", "pane": ["label": "agent 1", "live": true]],
            ["id": "b", "object": "s/b.json", "pane": "agent 2"],
            ["id": "c", "object": "s/c.json", "pane": NSNull()],
        ]]))
        #expect(idx.conversations.map(\.pane) == ["agent 1", "agent 2", nil])
    }

    @Test func theIndexSaysWhereASessionWorks() throws {
        let idx = try JSONDecoder().decode(LiveIndex.self, from: json(["conversations": [
            ["id": "a", "object": "s/a.json", "where": "worker copy"],
            ["id": "b", "object": "s/b.json"],
        ]]))
        #expect(idx.conversations.map(\.place) == ["worker copy", ""])
    }

    @Test func anIndexCanOnlyNamePlainObjectsBesideIt() {
        #expect(ObjectPath.valid("s/abc-1.json") && ObjectPath.valid("n/x_y.z.json"))
        for bad in ["../secret.json", "s/../x.json", "/etc/x.json", "http://x/y.json", "s/a/b.json", "s/x.txt", "S/x.json", ""] { #expect(!ObjectPath.valid(bad), "\(bad)") }
        // The one other shape: another machine's conversation. See MachineFieldsTests for the table.
        #expect(ObjectPath.valid("m/sigma/s/abc-1.json"))
    }

    @Test func aFolderSourceReadsTheFakeData() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-tests-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "conv-1", pane: "One", exchanges: FakeReaderData.exchanges(id: "conv-1", turns: 400, seed: 3))], to: dir)
        let src = FolderReaderSource(folder: dir)
        let idx = try await src.index()
        let e = try #require(idx.entry(forSession: "conv-1"))
        let whole = try LiveConversation.decode(try await src.object(e.object))
        #expect(whole.turns.count == 400)
        let n = try #require(e.newest)
        let newest = try LiveConversation.decode(try await src.object(n.object))
        #expect(newest.from == n.from && newest.total == 400 && newest.turns.last == whole.turns.last && newest.turns.count >= 10 && newest.turns.count <= 150)
        await #expect(throws: ReaderSourceError.badPath("../x.json")) { _ = try await src.object("../x.json") }
    }

    @Test func theLiteFolderIsFoundFromTheReaderPageAddress() {
        #expect(HTTPReaderSource.liveFolder(forReaderPage: URL(string: "http://localhost:8768/setup/transcript-reader/out/prototype.html#s=x")!)?.absoluteString == "http://localhost:8768/setup/transcript-reader/out/live/")
        #expect(HTTPReaderSource.liveFolder(forReaderPage: URL(string: "http://localhost:8768/setup/transcript-reader/out/live/index.html?turns=1")!)?.absoluteString == "http://localhost:8768/setup/transcript-reader/out/live/")
        #expect(HTTPReaderSource.liveFolder(forReaderPage: URL(string: "http://localhost:9/other.html")!) == nil)
    }
}

@Suite("Native reader: markdown, turns and tables") struct TurnTextTests {
    @Test func tablesAreParsedWithTheirCells() throws {
        let b = Markdown.blocks("| A | B \\| pipe | `c\\|d` |\n|:--|:-:|--:|\n| 1 | 2 |\n| x | y | z | extra |\n")
        guard case .table(let header, let rows, _) = try #require(b.first) else { Issue.record("no table: \(b)"); return }
        #expect(header.map(Markdown.plain) == ["A", "B | pipe", "c|d"])
        #expect(rows.count == 2)
        let t = TableModel(header: header, rows: rows)
        #expect(t.columns >= 3)
        #expect(t.mirror.text.components(separatedBy: "\n").first == "A\tB | pipe\tc|d")
        #expect(t.cellText(1, 2) == "")    // a short row is padded
    }

    @Test func anEmptyCellKeepsItsColumnAndTheColumnsKeepTheirAlignment() throws {
        let b = Markdown.blocks("| a | b | c |\n|:--|:-:|--:|\n| 1 |  | 3 |\n|  |  | z |\n")
        guard case .table(_, let rows, let align) = try #require(b.first) else { Issue.record("no table"); return }
        #expect(align == [0, 1, 2])
        #expect(rows.map { $0.map(Markdown.plain) } == [["1", "", "3"], ["", "", "z"]])
        let t = TurnTextMaker.make(Turn(uid: "u", reply: "| a | b |\n|--:|:-:|\n| 1 | 2 |"))
        #expect(BuildCache.decode(BuildCache.encode([t]))["u"]?.tables.first?.align == [2, 1])
    }

    @Test func aLonePipeIsJustAWord() {
        #expect(Markdown.blocks("a | b").allSatisfy { if case .paragraph = $0 { return true }; return false })
    }

    @Test func aTurnIsOneAttachmentCharacterPerTable() {
        let t = Turn(uid: "u", message: "m", reply: "Before\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter", stepKinds: ["ran", "read", "read"])
        let tt = TurnTextMaker.make(t)
        #expect(tt.tables.count == 1)
        #expect(tt.text.filter { $0 == "\u{FFFC}" }.count == 1)
        #expect(tt.text.contains("\u{25B6}\u{FE0E} 3 steps"))
        #expect(BuildCache.valid(tt))
        #expect(tt.runs.reduce(0) { $0 + Int($1.length) } == tt.length)
    }

    @Test func theHashFollowsEveryFieldTheTextIsBuiltFrom() {
        let a = Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], needsYou: false)
        let variants = [Turn(uid: "v", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"]),
                        Turn(uid: "u", who: "Wake", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"]),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r2", replyAt: 2, stepKinds: ["ran"], notes: ["n"]),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], needsYou: true),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: [], notes: ["ran", "n"]),
                        // Each field the header, the folds and the steps are built from.
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, notes: ["n"], steps: [TurnStep(kind: "ran", summary: "a")]),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, notes: ["n"], steps: [TurnStep(kind: "ran", failed: true)]),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, notes: ["n"], steps: [TurnStep(kind: "ran", notesBefore: 1)]),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], tools: 3),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], replyWords: 99),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], verdict: "no-action"),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], askState: "quiet"),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], quietBy: "q"),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], settledBy: "chat"),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], answeredBelow: true),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], typedAsk: true),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], reminds: true),
                        Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"], stopped: true)]
        for v in variants { #expect(v.hash != a.hash) }
        #expect(a.hash == Turn(uid: "u", who: "You", at: 1, message: "m", reply: "r", replyAt: 2, stepKinds: ["ran"], notes: ["n"]).hash)
    }
}

@Suite("Native reader: the build cache") struct BuildCacheTests {
    let turns = LiveConversationFixture.turns(60)

    @Test func aRoundTripGivesBackEveryTurn() {
        let built = turns.map { TurnTextMaker.make($0) }
        let back = BuildCache.decode(BuildCache.encode(built))
        #expect(back.count == built.count)
        for t in built {
            let b = back[t.uid]
            #expect(b?.text == t.text && b?.hash == t.hash && b?.runs == t.runs && b?.styles == t.styles && b?.links == t.links)
            #expect(b?.tables.map(\.mirror.text) == t.tables.map(\.mirror.text))
        }
    }

    @Test func onlyChangedTurnsAreBuiltAgain() {
        let (first, s1) = TurnBuild.build(turns, cached: [:])
        #expect(s1.built == 60 && s1.cached == 0)
        let cache = BuildCache.decode(BuildCache.encode(first))
        var changed = turns
        changed[10] = Turn(uid: changed[10].uid, message: "edited", reply: "new words")
        changed.append(Turn(uid: "new", reply: "a new turn"))
        let (second, s2) = TurnBuild.build(changed, cached: cache)
        #expect(s2.built == 2 && s2.cached == 59)
        #expect(second[10].text.contains("new words") && second.last?.uid == "new")
    }

    @Test func aTurnWithMoreThan65535TableRowsOrLinksIsCached() {
        let rows = (0..<70_000).map { "| r\($0) | [x](https://example.com/\($0)) |" }.joined(separator: "\n")
        let t = TurnTextMaker.make(Turn(uid: "big", reply: "| a | b |\n|---|---|\n" + rows))
        #expect(t.tables.first?.rows.count == 70_001)
        let back = BuildCache.decode(BuildCache.encode([t]))
        #expect(back["big"]?.tables.first?.rows.count == 70_001)
    }

    @Test func aDamagedFileReadsAsEmptyAndNeverCrashes() {
        let data = BuildCache.encode(turns.map { TurnTextMaker.make($0) })
        #expect(BuildCache.decode(Data()).isEmpty)
        #expect(BuildCache.decode(data.prefix(data.count / 2)).isEmpty)
        var other = data; other[4] = 9           // another format
        #expect(BuildCache.decode(other).isEmpty)
        var noise = Data(count: 4096); for i in 0..<noise.count { noise[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        #expect(BuildCache.decode(noise).isEmpty)
        var flipped = data
        for i in stride(from: 40, to: flipped.count, by: 97) { flipped[i] ^= 0x5A }
        for t in BuildCache.decode(flipped).values { #expect(BuildCache.valid(t)) }   // whatever survives can be assembled
    }

    @Test func filesAreWrittenAndMerged() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-cache-\(UUID().uuidString)")
        let built = turns.map { TurnTextMaker.make($0) }
        #expect(BuildCache.save(Array(built.prefix(50)), dir: dir, id: "conv/1"))
        #expect(BuildCache.load(dir, id: "conv/1").count == 50)
        let extra = Dictionary(uniqueKeysWithValues: built.suffix(10).map { ($0.uid, $0) })
        BuildCache.merge(dir: dir, id: "conv/1", order: built.map(\.uid), fresh: extra)
        #expect(BuildCache.load(dir, id: "conv/1").count == 60)
        #expect(BuildCache.load(nil, id: "x").isEmpty)
        #expect(!BuildCache.save(built, dir: URL(fileURLWithPath: "/dev/null/nope"), id: "x"))
    }
}

/// Made-up turns with tables, lists and code, for the tests.
enum LiveConversationFixture {
    static func turns(_ n: Int) -> [Turn] {
        let objs = FakeReaderData.exchanges(id: "fixture", turns: n, seed: 21)
        let data = try! JSONSerialization.data(withJSONObject: ["id": "fixture", "exchanges": objs])
        return try! LiveConversation.decode(data).turns
    }
}

@Suite("Native reader: find and copy through tables") struct MirrorTests {
    @MainActor func assembled(_ replies: [String], buttons: [TurnButton] = TurnButtons.all) -> Assembled {
        Assembler.assemble(replies.enumerated().map { TurnTextMaker.make(Turn(uid: "t\($0.offset)", reply: $0.element), buttons: buttons) })
    }

    @Test @MainActor func copyWritesATableAsTabSeparatedRows() {
        let a = assembled(["Intro\n\n| h1 | h2 |\n|---|---|\n| a | b |\n| c | d |\n\nOutro"])
        let s = a.text.string as NSString
        let copy = a.mirror.copyText(s, range: NSRange(location: 0, length: s.length))
        #expect(copy.contains("Intro\nh1\th2\na\tb\nc\td\nOutro"))
        #expect(!copy.contains("\u{FFFC}"))
        // A copy that ends right after the table still gets it whole.
        let at = a.mirror.offsets[0]
        #expect(a.mirror.copyText(s, range: NSRange(location: at, length: 1)) == "h1\th2\na\tb\nc\td")
    }

    @Test @MainActor func findSeesWordsInsideTablesAndInTheTextInOrder() {
        let a = assembled(["needle first", "| x | y |\n|---|---|\n| hay | needle |", "last needle"])
        let s = a.text.string as NSString
        let hits = a.mirror.search("NEEDLE", in: s)
        #expect(hits.count == 3)
        #expect(hits.map(\.location) == hits.map(\.location).sorted())
        guard case .table(let i, _) = a.mirror.place(hits[1].location) else { Issue.record("the second hit is not in the table"); return }
        let cell = a.mirror.cellHit(table: i, range: hits[1])
        #expect(cell.row == 1 && cell.col == 1 && cell.start == 0 && cell.length == 6)
        // Text hits map back to the storage.
        let r = a.mirror.storageRange(hits[2])
        #expect(s.substring(with: r).lowercased() == "needle")
    }

    @Test @MainActor func offsetsMapBothWaysAroundTables() {
        // No buttons: a copy turns the spaces that set a button apart into one, so its length is the mirror's only without them.
        let a = assembled(["one", "| a | b |\n|---|---|\n| 1 | 2 |", "two", "| c |\n|---|\n| 3 |", "three"], buttons: [])
        let s = a.text.string as NSString
        for o in stride(from: 0, to: s.length, by: 1) where a.mirror.tableIndex(atStorage: o) == nil {
            let m = a.mirror.mirrorOffset(o)
            guard case .text(let back) = a.mirror.place(m) else { Issue.record("offset \(o) lands in a table"); continue }
            #expect(back == o)
        }
        #expect(a.mirror.length - a.mirror.leading == a.mirror.copyText(s, range: NSRange(location: 0, length: s.length)).utf16.count, "a copy leaves out the text's one-point first paragraph")
    }

    @Test @MainActor func aLiveAppendExtendsTheMirror() {
        let a = assembled(["| a |\n|---|\n| 1 |"])
        var starts = a.starts
        let piece = TurnTextMaker.make(Turn(uid: "n", reply: "| b |\n|---|\n| needle |"))
        _ = Assembler.append([piece], to: a.text, starts: &starts, mirror: a.mirror, cache: AttributeCache())
        #expect(a.mirror.count == 2 && starts.count == 2)
        #expect(a.mirror.search("needle", in: a.text.string as NSString).count == 1)
        a.mirror.truncate(from: starts[1])
        #expect(a.mirror.count == 1)
    }

    @Test @MainActor func replacingOneTurnGivesWhatAFreshAssemblyGives() {
        let table = { (n: Int, cols: Int) in "| " + (0..<cols).map { "c\($0)" }.joined(separator: " | ") + " |\n|" + String(repeating: "---|", count: cols) + "\n| " + (0..<cols).map { "v\(n)x\($0) needle" }.joined(separator: " | ") + " |" }
        let replies = ["one needle", table(1, 2), "two", table(3, 3) + "\n\nbetween\n\n" + table(4, 1), "four needle", table(5, 2), "last"]
        let replacements: [String] = ["", "short", "a much longer reply with a needle in it and more words after it\n\n" + table(9, 4), table(8, 2) + "\n\n" + table(7, 2) + "\n\n" + table(6, 5)]
        for index in replies.indices {
            for newReply in replacements {
                let a = assembled(replies)
                let s = a.text
                let start = a.starts[index], end = index + 1 < a.starts.count ? a.starts[index + 1] : s.length
                let piece = Assembler.piece(TurnTextMaker.make(Turn(uid: "t\(index)", reply: newReply)), cache: AttributeCache())
                s.replaceCharacters(in: NSRange(location: start, length: end - start), with: piece.text)
                a.mirror.replace(range: NSRange(location: start, length: end - start), newLength: piece.text.length, with: piece.tables.map { (start + $0.offset, $0.table, $0.attachment) })
                var expected = replies; expected[index] = newReply
                let fresh = assembled(expected)
                let label = "turn \(index) -> \(newReply.prefix(12))"
                #expect(s.string == fresh.text.string, "\(label): the text")
                #expect(a.mirror.offsets == fresh.mirror.offsets && a.mirror.starts == fresh.mirror.starts, "\(label): offsets and starts")
                #expect(a.mirror.storageLength == fresh.mirror.storageLength && a.mirror.length == fresh.mirror.length, "\(label): lengths")
                let ns = s.string as NSString
                #expect(a.mirror.copyText(ns, range: NSRange(location: 0, length: ns.length)) == fresh.mirror.copyText(ns, range: NSRange(location: 0, length: ns.length)), "\(label): copy")
                #expect(a.mirror.search("needle", in: ns) == fresh.mirror.search("needle", in: ns), "\(label): find")
            }
        }
    }
}
