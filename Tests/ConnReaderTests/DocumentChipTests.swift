import Testing
import Foundation
@testable import ConnReader

/// Slice D5's chips: the line "Files" and a link for each file a turn names, built into the turn's text. Built text only (no view).
@Suite("Native reader: the file chips of a turn") struct DocumentChipTests {
    static let plan = DocumentRef(id: "a1b2c3d4e5", name: "plan.md", path: "/w/notes/plan.md", dir: "/w/notes", mention: "plan.md")
    static let page = DocumentRef(id: "b1b2c3d4e5", name: "index.html", path: "/w/site/index.html", dir: "/w/site", kind: "html")
    static let shot = DocumentRef(id: "c1b2c3d4e5", name: "shot.png", path: "/w/site/shot.png", dir: "/w/site", kind: "image")
    static let note = DocumentRef(id: "d1b2c3d4e5", name: "archive.bin", path: "/w/other/archive.bin", dir: "/w/other", kind: "note")

    func turn(_ uid: String = "u1", message: String = "hi", reply: String = "an answer", documents: [DocumentRef] = [], inputDocuments: [DocumentRef] = []) -> Turn {
        Turn(uid: uid, who: "You", at: 1_797_000_000, message: message, reply: reply, replyAt: 1_797_000_100, documents: documents, inputDocuments: inputDocuments)
    }

    /// Each run of a built turn with its text, link and style.
    func runs(_ t: TurnText) -> [(text: String, link: String?, style: StyleKey)] {
        let ns = t.text as NSString
        var at = 0
        return t.runs.map { r in
            defer { at += Int(r.length) }
            return (ns.substring(with: NSRange(location: at, length: Int(r.length))), r.link >= 0 ? t.links[Int(r.link)] : nil, t.styles[Int(r.style)])
        }
    }
    func lines(_ t: TurnText) -> [String] { t.text.components(separatedBy: "\n") }
    func chip(_ d: DocumentRef, _ mark: String) -> String { "\u{00A0}\(mark)\u{00A0}\(d.name)\u{00A0}" }
    /// Whether a link is a per-turn button's (Reply, from slice D1) and not one the turn's words or files make.
    func isButton(_ link: String) -> Bool { TurnButtons.all.contains { ReaderAction.turn($0.name, $0.arg).link == link } }

    @Test func aReplyThatNamesFilesGetsOneLineOfChipsInTheBuildersOrderWithThePagesMarks() throws {
        let t = TurnTextMaker.make(turn(documents: [Self.plan, Self.page, Self.shot]))
        let line = try #require(lines(t).first { $0.hasPrefix("Files\t") })
        #expect(line == "Files\t" + chip(Self.plan, "\u{25A4}") + "  " + chip(Self.page, "\u{25E7}") + "  " + chip(Self.shot, "\u{25A3}"), "\(line)")
        let chips = runs(t).filter { $0.link.map { !isButton($0) } ?? false }
        #expect(chips.map(\.link) == [Self.plan, Self.page, Self.shot].map { ReaderAction.turn("doc", $0.id).link })
        #expect(chips.map(\.text) == [chip(Self.plan, "\u{25A4}"), chip(Self.page, "\u{25E7}"), chip(Self.shot, "\u{25A3}")])
        // The chip is the page's blue file chip (slice Q2), on the iPhone too since it opens the view there (slice Q10); the line comes after the reply and before the stopped line and the steps.
        #expect(chips.allSatisfy { $0.style.tag == .doc })
        let all = t.text.spaced.components(separatedBy: "\n")
        #expect(all.firstIndex { $0.hasSuffix(" Reply") }! < all.firstIndex { $0.hasPrefix("Files\t") }!, "the reply's header line comes before its files")
        // Each link reads back as the turn action `doc` with the file's id.
        for d in [Self.plan, Self.page, Self.shot] { #expect(URL(string: ReaderAction.turn("doc", d.id).link).flatMap(ReaderAction.init) == .turn("doc", d.id)) }
    }

    @Test func aTurnWithNoFileHasTheTextItHadBeforeTheSlice() {
        let plain = TurnTextMaker.make(turn())
        #expect(!plain.text.contains("Files") && plain.links.allSatisfy(isButton))
        // A turn whose files are all ones the app does not open draws nothing either: the same text, runs and links.
        let odd = DocumentRef(id: "e1b2c3d4e5", name: "thing.xyz", kind: "something-new")
        let none = TurnTextMaker.make(turn(documents: [Self.note, odd], inputDocuments: [Self.note]))
        #expect(none.text == plain.text && none.runs == plain.runs && none.links == plain.links && none.styles == plain.styles)
    }

    @Test func aMessageThatNamesFilesGetsItsLineUnderTheMessageAndAboveTheReply() throws {
        let t = TurnTextMaker.make(turn(inputDocuments: [Self.plan]))
        let all = t.text.spaced.components(separatedBy: "\n")
        let at = try #require(all.firstIndex { $0.hasPrefix("Files\t") || $0.hasPrefix("Files ") })
        #expect(all[at - 1] == "hi" && all[at + 1].hasSuffix(" Reply"), "\(all)")
        // It sits inside the bubble, at the words' own indent.
        let style = try #require(runs(t).first { $0.text.hasPrefix("Files") }?.style)
        #expect(style.para.indent == Float(CardLook.metrics(.you).indent))
        // The reply's chips are under the reply, flush with its text.
        let reply = TurnTextMaker.make(turn(documents: [Self.plan]))
        #expect(runs(reply).first { $0.text.hasPrefix("Files") }.map { $0.style.para.indent } == Float(CardLook.metrics(.reply).indent))
        // A message and a reply that both name files have both lines, each with its own links.
        let both = TurnTextMaker.make(turn(documents: [Self.page], inputDocuments: [Self.plan]))
        #expect(lines(both).filter { $0.hasPrefix("Files\t") }.count == 2 && both.links.filter { $0.contains("a=doc") }.count == 2)
    }

    @Test func moreThanEightFilesShowEightAndTheRestAreCounted() throws {
        let docs = (0..<11).map { DocumentRef(id: "f\($0)b2c3d4e5", name: "part\($0).md") }
        let t = TurnTextMaker.make(turn(documents: docs))
        let line = try #require(lines(t).first { $0.hasPrefix("Files\t") })
        #expect(t.links.filter { $0.contains("a=doc") }.count == 8 && line.contains("part7.md") && !line.contains("part8.md") && line.hasSuffix("  and 3 more"), "\(line)")
        #expect(runs(t).first { $0.text.contains("and 3 more") }?.link == nil, "the count is not a link")
        let eight = TurnTextMaker.make(turn(documents: Array(docs.prefix(8))))
        #expect(!eight.text.contains("more"))
    }

    @Test func aFileTheObjectDoesNotListAMissingRecordDrawsNothing() throws {
        let object: [String: Any] = ["id": "x", "documents": ["k1": ["name": "plan.md", "path": "/w/plan.md", "dir": "/w"]],
                                     "exchanges": [["uid": "a", "input": "hi", "reply": "ok", "documents": ["k1", "k-missing"], "input_documents": ["k-missing"]]]]
        let conv = try LiveConversation.decode(try JSONSerialization.data(withJSONObject: object))
        let t = TurnTextMaker.make(conv.turns[0])
        #expect(t.links.filter { $0.contains("a=doc") } == [ReaderAction.turn("doc", "k1").link])
        #expect(!t.text.contains("k-missing") && lines(t).filter { $0.hasPrefix("Files\t") }.count == 1, "the message's only file is not listed, so its line is not drawn")
    }

    @Test func aNoteAnUnknownKindAnIdALinkCannotCarryAndARepeatAreNotChips() {
        let odd = DocumentRef(id: "e1b2c3d4e5", name: "thing.xyz", kind: "something-new")
        let spaced = DocumentRef(id: "an id with spaces", name: "bad.md")
        let t = TurnTextMaker.make(turn(documents: [Self.note, odd, spaced, Self.plan, Self.plan]))
        #expect(t.links.filter { $0.contains("a=doc") } == [ReaderAction.turn("doc", Self.plan.id).link])
        #expect(!t.text.contains("archive.bin") && !t.text.contains("thing.xyz") && !t.text.contains("bad.md"))
    }

    @Test func aLongNameIsCutInTheMiddleAndAnEmptyNameIsNamedByItsPath() throws {
        let long = DocumentRef(id: "g1b2c3d4e5", name: String(repeating: "x", count: 90) + ".md", path: "/w/long.md")
        let none = DocumentRef(id: "h1b2c3d4e5", name: "", path: "/w/side/unnamed.md")
        let weird = DocumentRef(id: "i1b2c3d4e5", name: "a\nb\u{202E}c.md")
        let t = TurnTextMaker.make(turn(documents: [long, none, weird]))
        let line = try #require(lines(t).first { $0.hasPrefix("Files\t") })
        #expect(line.contains("\u{2026}") && line.contains(".md\u{00A0}") && !line.contains(String(repeating: "x", count: 60)))
        #expect(line.contains("unnamed.md") && line.contains("a b c.md") && !line.contains("\u{202E}"))
    }

    @Test func aFileAddedToOneTurnMovesOnlyThatTurnsHashAndTheCacheKeepsTheChips() throws {
        let a = turn("a", documents: [Self.plan]), b = turn("b", message: "second", documents: []), c = turn("c", message: "third")
        let first = [a, b, c]
        let (built, _) = TurnBuild.build(first, cached: [:], parallel: false)
        let cached = Dictionary(uniqueKeysWithValues: built.map { ($0.uid, $0) })
        // Later the reader's object lists a file for turn b too: only b's hash moved, so only b is built again.
        let b2 = turn("b", message: "second", documents: [Self.page])
        #expect(b2.hash != b.hash && a.hash == turn("a", documents: [Self.plan]).hash && c.hash == turn("c", message: "third").hash)
        let (rebuilt, stats) = TurnBuild.build([a, b2, c], cached: cached, parallel: false)
        #expect(stats.cached == 2 && stats.built == 1)
        #expect(rebuilt[1].text.contains("index.html") && !rebuilt[0].text.contains("index.html"))
        // A file's size and time are not text: they rebuild nothing.
        let moved = DocumentRef(id: Self.plan.id, name: "plan.md", path: "/w/notes/plan.md", dir: "/w/notes", mention: "plan.md", size: 999, mtime: 5)
        #expect(turn("a", documents: [moved]).hash == a.hash)
        // The cache file round-trips the chips and their links.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chips-cache-\(UUID().uuidString)")
        let chipTurn = TurnTextMaker.make(turn("chips", documents: [Self.plan, Self.page, Self.shot]))
        #expect(BuildCache.save([chipTurn], dir: dir, id: "chips"))
        let back = try #require(BuildCache.load(dir, id: "chips")["chips"])
        #expect(back.text == chipTurn.text && back.runs == chipTurn.runs && back.links == chipTurn.links && back.styles == chipTurn.styles && back.hash == chipTurn.hash)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func aFilePathNeedsADoorThePhoneHasNoneAndAChipDoesNot() {
        #expect(ReaderAction.file("/w/plan.md").needsEditor && !ReaderAction.turn("doc", Self.plan.id).needsEditor)
        #expect(!ReaderAction.turn("pin", nil).needsEditor && !ReaderAction.toggle("reply").needsEditor && !ReaderAction.copyCode.needsEditor && !ReaderAction.step(1).needsEditor)
    }
}
