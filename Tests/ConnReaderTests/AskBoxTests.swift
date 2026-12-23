import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

// Slice C4 (the planning notes): the box over a folded asking reply, the fold of an asking reply, the "Answer sheet" button and, since slice D4,
// its handler, which opens the native answer sheet. The page's rules are `replyCard` in `prototype/template.html`; the cases below are its own.

private func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }

/// A turn as the reader's build writes it, decoded as the app decodes it.
private func turn(_ reply: String = "", uid: String = "u1", _ f: (inout [String: Any]) -> Void = { _ in }) -> Turn {
    var o: [String: Any] = ["uid": uid, "label": "You", "input": "hi", "reply": reply, "reply_at": 1_796_000_100.0]
    f(&o)
    return try! LiveConversation.decode(try! JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
}

private func asking(_ f: @escaping (inout [String: Any]) -> Void = { _ in }) -> (inout [String: Any]) -> Void {
    { o in o["verdict"] = "needs-you"; o["ask_state"] = "open"; f(&o) }
}

private func cards(_ n: Int) -> [[String: Any]] { (1...n).map { ["key": "E\($0)", "q": "Question \($0)?", "rec": $0 % 2 == 1 ? "option \($0)" : ""] } }

/// Each run of a built turn with its text, link and style.
private func runs(_ t: TurnText) -> [(text: String, link: String?, style: StyleKey)] {
    let ns = t.text as NSString
    var at = 0
    return t.runs.map { r in
        defer { at += Int(r.length) }
        return (ns.substring(with: NSRange(location: at, length: Int(r.length))), r.link >= 0 ? t.links[Int(r.link)] : nil, t.styles[Int(r.style)])
    }
}

/// The text of the box: the runs that carry the tinted box flags, joined.
private func boxText(_ t: TurnText) -> String { runs(t).filter { $0.style.box && $0.style.boxTint }.map(\.text).joined() }

@Suite("Native reader: the asks box, what it holds") struct AskBoxRowsTests {
    @Test func aCardIsItsKeyItsQuestionAndItsRecommendedAnswer() {
        let t = turn("Pick one.", asking { $0["sheet_cards"] = cards(1) })
        #expect(AskBox.rows(for: t) == [AskBox.Row(key: "E1", text: "Question 1?", rec: "option 1")])
        // A card that names no recommendation has none; a card with no question keeps its key.
        let bare = turn("x", asking { $0["sheet_cards"] = [["key": "A1", "q": "Which?"], ["key": "A2"]] })
        #expect(AskBox.rows(for: bare) == [AskBox.Row(key: "A1", text: "Which?"), AskBox.Row(key: "A2", text: "")])
    }

    @Test func fourCardsAreAllShownAndTheFifthIsACount() {
        #expect(AskBox.rows(for: turn("x", asking { $0["sheet_cards"] = cards(4) }))?.count == 4)
        let five = AskBox.rows(for: turn("x", asking { $0["sheet_cards"] = cards(5) }))
        #expect(five?.count == 5 && five?.last == AskBox.Row(text: "and 1 more in the answer sheet", isNote: true) && five?.dropLast().allSatisfy { !$0.isNote } == true)
        // The sheet's own count wins when it is given, as `sheet_count || cards.length` on the page: nine questions with three cards, and a count smaller than the list.
        let nine = AskBox.rows(for: turn("x", asking { $0["sheet_cards"] = cards(3); $0["sheet_count"] = 9 }))
        #expect(nine?.map(\.text) == ["Question 1?", "Question 2?", "Question 3?", "and 5 more in the answer sheet"])
        let eight = AskBox.rows(for: turn("x", asking { $0["sheet_cards"] = cards(8); $0["sheet_count"] = 9 }))
        #expect(eight?.count == 5 && eight?.last?.text == "and 5 more in the answer sheet")
        let fewer = AskBox.rows(for: turn("x", asking { $0["sheet_cards"] = cards(6); $0["sheet_count"] = 2 }))
        #expect(fewer?.count == 4 && fewer?.contains { $0.isNote } == false, "a count of 2 is not more than 4: no note")
    }

    @Test func askingLinesAreTheLaterOnesWithTheirListMarkerTakenOff() {
        let reply = "First line asks?\nSecond line asks?\n- Third asks: A or B?\n* Fourth asks?\n1. Fifth asks?\n12) Sixth asks?\nSeventh asks?"
        let one = turn(reply, asking { $0["ask_lines"] = [0, 1, 2] })
        #expect(AskBox.rows(for: one) == [AskBox.Row(text: "Third asks: A or B?")], "lines 0 and 1 are in the clipped reply anyway")
        let three = turn(reply, asking { $0["ask_lines"] = [2, 3, 4] })
        #expect(AskBox.rows(for: three)?.map(\.text) == ["Third asks: A or B?", "Fourth asks?", "Fifth asks?"])
        let four = turn(reply, asking { $0["ask_lines"] = [2, 3, 4, 5] })
        #expect(AskBox.rows(for: four)?.map(\.text) == ["Third asks: A or B?", "Fourth asks?", "Fifth asks?", "and 1 more below"] && AskBox.rows(for: four)?.last?.isNote == true)
        let six = turn(reply, asking { $0["ask_lines"] = [2, 3, 4, 5, 6] })
        #expect(AskBox.rows(for: six)?.last?.text == "and 2 more below")
        // Cards win over lines, as on the page.
        let both = turn(reply, asking { $0["ask_lines"] = [2, 3]; $0["sheet_cards"] = cards(1) })
        #expect(AskBox.rows(for: both)?.map(\.key) == ["E1"])
    }

    @Test func aReplyWhoseOnlyAskingLinesAreTheFirstTwoHasNoBox() {
        #expect(AskBox.rows(for: turn("a?\nb?\nc.", asking { $0["ask_lines"] = [0, 1] })) == nil)
        #expect(AskBox.rows(for: turn("a?", asking { $0["ask_lines"] = [0] })) == nil)
        #expect(AskBox.rows(for: turn("a?", asking())) == nil, "nothing asks beyond the clipped reply and no sheet")
    }

    @Test func theMarkerStripIsThePagesPattern() {
        for (line, want) in [("- a", "a"), ("* a", "a"), ("1. a", "a"), ("12) a", "a"), ("  - indented", "indented"), ("\t* tabbed", "tabbed"), ("-a", "-a"), ("a - b", "a - b"),
                             ("1.a", "1.a"), ("\u{2022} bullet", "\u{2022} bullet"), ("", ""), ("- ", "")] {
            #expect(AskBox.stripMarker(line) == want, "\(line)")
        }
    }

    @Test func anAskingLinePastTheEndOfTheReplyIsACountedRowThatDrawsNothing() {
        let t = turn("one\ntwo", asking { $0["ask_lines"] = [5, 6, 7, 8] })
        let rows = AskBox.rows(for: t)
        #expect(rows?.count == 4 && rows?.prefix(3).allSatisfy { $0.isEmpty && $0.text.isEmpty } == true && rows?.last?.text == "and 1 more below")
        // An empty line and a Windows line ending give the same: counted, not drawn, and no carriage return in a row.
        let crlf = turn("a\r\nb\r\n- c\r\n\r\n- e", asking { $0["ask_lines"] = [2, 3, 4] })
        #expect(AskBox.rows(for: crlf) == [AskBox.Row(text: "c"), AskBox.Row(text: ""), AskBox.Row(text: "e")])
    }

    @Test func aTurnThatDoesNotNeedYouHasNoBox() {
        let f: (inout [String: Any]) -> Void = { $0["sheet_cards"] = cards(2); $0["ask_lines"] = [2, 3] }
        #expect(AskBox.rows(for: turn("a\nb\nc\nd", f)) == nil, "no verdict")
        for (verdict, state) in [("needs-you", "settled"), ("needs-you", "quiet"), ("no-action", "open"), ("none", "")] {
            #expect(AskBox.rows(for: turn("a\nb\nc\nd") { f(&$0); $0["verdict"] = verdict; $0["ask_state"] = state }) == nil, "\(verdict) \(state)")
        }
        #expect(AskBox.rows(for: turn("a\nb\nc\nd") { f(&$0); $0["verdict"] = "needs-you" }) != nil, "an ask state not given reads as open, as on the page")
    }
}

@Suite("Native reader: inline markdown in a row") struct AskBoxInlineTests {
    @Test func aRowReadsInlineMarkdownOnly() {
        let i = AskBox.inline("Use `code` and **bold** and *soft* and ~~gone~~ and [a link](https://example.com/x)?")
        #expect(i.map(\.text).joined() == "Use code and bold and soft and gone and a link?")
        #expect(i.first { $0.text == "code" }?.code == true && i.first { $0.text == "bold" }?.bold == true && i.first { $0.text == "soft" }?.italic == true && i.first { $0.text == "gone" }?.strike == true)
        #expect(i.first { $0.text == "a link" }?.link?.absoluteString == "https://example.com/x")
        // Block syntax is words: the page's row is inline only.
        #expect(AskBox.inline("# not a heading").map(\.text).joined() == "# not a heading")
        #expect(AskBox.inline("> not a quote").map(\.text).joined() == "> not a quote")
        // Only a web address links; a picture is its description; an empty row is nothing.
        let hostile = AskBox.inline("[x](javascript:alert(1)) and [y](file:///etc/hosts)")
        #expect(hostile.map(\.text).joined() == "x and y" && hostile.allSatisfy { $0.link == nil })
        #expect(AskBox.inline("![A diagram](https://example.com/d.png)").first?.image == true)
        #expect(AskBox.inline("").isEmpty)
    }

    @Test func aCardKeyIsBoldBeforeItsQuestionAndTheRecommendationFollows() {
        let row = AskBox.Row(key: "E1", text: "Which **one**?", rec: "the `first`")
        let main = AskBox.main(row), rec = AskBox.recommended(row)
        #expect(main.first == Inline(text: "E1", bold: true) && main.map(\.text).joined() == "E1 Which one?")
        #expect(rec.map(\.text).joined() == " - recommended: the first" && rec.last?.code == true)
        #expect(AskBox.recommended(AskBox.Row(key: "E1", text: "q")).isEmpty && AskBox.recommended(AskBox.Row(key: "E1", text: "q", rec: "")).isEmpty)
        #expect(AskBox.main(AskBox.Row(text: "and 3 more below", isNote: true)).map(\.text) == ["and 3 more below"])
    }
}

@Suite("Native reader: the asks box in the text") struct AskBoxTextTests {
    /// A 200-word reply whose lines 2 to 4 ask, so they are behind the fold, with a first paragraph that fills the clipped part.
    static func longReply() -> String { words(100, "head") + "\n\n- Which of these `two` do you want?\n- Should I **keep** it? See [the notes](https://example.com/n).\n- Do I also touch /tmp/plan.md?\n\n" + words(100, "tail") }
    static let lines: (inout [String: Any]) -> Void = { $0["ask_lines"] = [0, 2, 3, 4] }

    @Test func aLongAskingReplyIsFoldedWithTheBoxAboveItsBody() {
        let reply = words(89, "head") + "\n\n- Which of these two?\n- Should I keep it?\n- Do I also touch it?\n- And a fourth thing?\n\n" + words(100, "tail")
        let t = turn(reply, asking { $0["ask_lines"] = [2, 3, 4, 5] })
        let folded = TurnTextMaker.make(t)
        // The clipped reply keeps its first blocks and its fold link; the box lists the asking lines that are behind the fold.
        let shown = folded.clipped(width: 600)
        #expect(shown.text.contains("head1 ") && !shown.text.contains("tail100") && folded.links.contains("conn-reader:toggle?k=reply"))
        #expect(boxText(folded) == "Which of these two?\u{2028}Should I keep it?\u{2028}Do I also touch it?\u{2028}and 1 more below\n")
        let lines = folded.text.spaced.components(separatedBy: "\n")
        let replyLine = lines.firstIndex { $0.hasSuffix(" Reply") }, boxLine = lines.firstIndex { $0.hasPrefix("Which of these two?") }, bodyLine = lines.firstIndex { $0.contains("head1 head2") }
        #expect(replyLine != nil && boxLine != nil && bodyLine != nil && replyLine! < boxLine! && boxLine! < bodyLine!, "the box is its own paragraph between the reply's header line and the body")
        // It is one paragraph drawn by the box fragment: both flags, the indent and the tail of the code box, nothing else carries the tint.
        let box = runs(folded).filter { $0.style.boxTint }
        #expect(!box.isEmpty && box.allSatisfy { $0.style.box && $0.style.para.indent == 12 + Float(CardLook.metrics(.replyNeeds).indent) && $0.style.para.tail == 12 + Float(CardLook.metrics(.replyNeeds).tail) })
        #expect(!folded.opened)
    }

    @Test func openingTheReplyTakesTheBoxAway() {
        let t = turn(AskBoxTextTests.longReply(), asking(AskBoxTextTests.lines))
        #expect(!boxText(TurnTextMaker.make(t)).isEmpty)
        let open = TurnTextMaker.make(t, open: ["reply"])
        #expect(boxText(open).isEmpty && !runs(open).contains { $0.style.boxTint } && open.text.contains("tail100") && open.opened)
        // Folding it again gives the folded text back, exactly.
        #expect(TurnTextMaker.make(t, open: []).text == TurnTextMaker.make(t).text)
    }

    @Test func theBoxIsOnlyForAReplyThatIsClipped() {
        let f = asking { $0["ask_lines"] = [2, 3] }
        let tail = "\n\nthird asks here?\nfourth asks here?"
        let short = TurnTextMaker.make(turn(words(30) + tail, f))
        #expect(boxText(short).isEmpty && !short.text.contains("Show full"), "a reply that is not folded has no box: its lines are in front of you")
        // 90 words is not folded; 91 is, and then the box is there with the lines that went behind the fold.
        let ninety = turn(words(84) + tail, f), ninetyOne = turn(words(85) + tail, f)
        #expect(ninety.replyWords == 90 && ninetyOne.replyWords == 91)
        let whole = TurnTextMaker.make(ninety), folded = TurnTextMaker.make(ninetyOne)
        #expect(boxText(whole).isEmpty && !whole.text.contains("Show full"))
        #expect(boxText(folded) == "third asks here?\u{2028}fourth asks here?\n" && folded.links.contains("conn-reader:toggle?k=reply"))
        // One long paragraph: the box shows the line that went behind the clip.
        let paragraph = turn(words(400) + "\nq1 asks?\nq2 asks?", asking { $0["ask_lines"] = [1, 2] })
        #expect(boxText(TurnTextMaker.make(paragraph)) == "q2 asks?\n" && TurnTextMaker.make(paragraph).links.contains("conn-reader:toggle?k=reply"))
        // Over 90 words is clipped whatever it holds, one table too, and has the box.
        let table = "| a | b |\n|---|---|\n| " + words(60, "x") + " | " + words(60, "y") + " |"
        let tableReply = TurnTextMaker.make(turn(table, asking { $0["sheet_cards"] = cards(2) }))
        #expect(tableReply.text.contains("Show full reply (") && !boxText(tableReply).isEmpty)
    }

    @Test func aTypedAskWithCardsKeepsItsBoxWhetherClippedOrOpen() {
        let typed: (inout [String: Any]) -> Void = asking { $0["typed"] = ["id": "r1"]; $0["sheet_cards"] = cards(6); $0["sheet_count"] = 9 }
        let expected = "E1 Question 1? - recommended: option 1\u{2028}E2 Question 2?\u{2028}E3 Question 3? - recommended: option 3\u{2028}E4 Question 4?\u{2028}and 5 more in the answer sheet\n"
        let short = TurnTextMaker.make(turn("A short reply that does not repeat them.", typed))
        #expect(boxText(short) == expected, "not clipped, and still there")
        let long = turn(words(150), typed)
        #expect(boxText(TurnTextMaker.make(long)) == expected && boxText(TurnTextMaker.make(long, open: ["reply"])) == expected)
        // The same cards on a reply that is not a typed ask: gone once the reply is open or short.
        let plain: (inout [String: Any]) -> Void = asking { $0["sheet_cards"] = cards(6); $0["sheet_count"] = 9 }
        #expect(boxText(TurnTextMaker.make(turn(words(150), plain))) == expected && boxText(TurnTextMaker.make(turn(words(150), plain), open: ["reply"])).isEmpty)
        #expect(boxText(TurnTextMaker.make(turn("short", plain))).isEmpty)
    }

    @Test func aRowIsDrawnAsTheReplyDrawsItsOwnText() {
        let t = TurnTextMaker.make(turn(AskBoxTextTests.longReply(), asking(AskBoxTextTests.lines)))
        let box = runs(t).filter { $0.style.boxTint }
        #expect(box.first { $0.text == "two" }?.style.codeBack == true, "a code span")
        #expect(box.first { $0.text == "keep" }?.style.font.bold == true, "bold")
        #expect(box.first { $0.text == "the notes" }?.link == "https://example.com/n", "a web link")
        #expect(box.first { $0.text == "/tmp/plan.md" }?.link == ReaderAction.file("/tmp/plan.md").link, "a path that opens in the Editor")
        // Cards: the key bold, the question as text, the recommended answer and the count note secondary.
        let c = TurnTextMaker.make(turn(words(150), asking { $0["sheet_cards"] = cards(5) }))
        let cr = runs(c).filter { $0.style.boxTint }
        #expect(cr.first?.text == "E1" && cr.first?.style.font.bold == true && cr.first?.style.color == .label)
        #expect(cr.first { $0.text == " - recommended: option 1" }?.style.color == .secondary)
        #expect(cr.first { $0.text == "and 1 more in the answer sheet" }?.style.color == .secondary && cr.first { $0.text == "and 1 more in the answer sheet" }?.style.font.size == 12)
    }

    @Test func anAskingReplyBodyIsTheBodyAnyReplyHas() {
        // Opened, an asking reply's text is the text of the same reply that does not ask, apart from the header's tag: nothing else moved.
        let body = AskBoxTextTests.longReply()
        let asks = TurnTextMaker.make(turn(body, asking(AskBoxTextTests.lines)), open: ["reply"])
        let calm = TurnTextMaker.make(turn(body) { $0["verdict"] = "no-action"; $0["ask_lines"] = [0, 2, 3, 4] }, open: ["reply"])
        // (The first three lines are the message's line, the message and the card's header line, which holds the tag.)
        #expect(asks.text.components(separatedBy: "\n").dropFirst(3) == calm.text.components(separatedBy: "\n").dropFirst(3))
        // Folded, the same body is under the box: without the box's paragraph and its spacer the text is the text of the reply that does not ask.
        let foldedAsks = TurnTextMaker.make(turn(body, asking(AskBoxTextTests.lines))), foldedCalm = TurnTextMaker.make(turn(body) { $0["verdict"] = "no-action" })
        let withoutBox = foldedAsks.text.replacingOccurrences(of: boxText(foldedAsks) + "\n", with: "")
        #expect(withoutBox.components(separatedBy: "\n").dropFirst(3) == foldedCalm.text.components(separatedBy: "\n").dropFirst(3))
        // Every turn that has no box is built as before: a settled ask with cards, a short reply, a reply with no verdict.
        for f: (inout [String: Any]) -> Void in [{ $0["verdict"] = "needs-you"; $0["ask_state"] = "settled"; $0["sheet_cards"] = cards(3) }, { $0["verdict"] = "none" }, { _ in }] {
            #expect(runs(TurnTextMaker.make(turn(body, f))).allSatisfy { !$0.style.boxTint })
        }
    }

    @Test func anAskThatIsSettledByALiveUpdateLosesItsBoxAndChangesItsLink() {
        let f: (inout [String: Any]) -> Void = { $0["sheet"] = "abcd1234:1797000000"; $0["sheet_cards"] = cards(2); $0["verdict"] = "needs-you" }
        let stillOpen = turn(words(150)) { f(&$0); $0["ask_state"] = "open" }
        let answered = turn(words(150)) { f(&$0); $0["ask_state"] = "settled" }
        #expect(stillOpen.hash != answered.hash, "the cache builds it again")
        let a = TurnTextMaker.make(stillOpen, buttons: TurnButton.sheetEntries), b = TurnTextMaker.make(answered, buttons: TurnButton.sheetEntries)
        #expect(!boxText(a).isEmpty && boxText(b).isEmpty)
        let (an, bn) = (a.text.spaced, b.text.spaced)
        #expect(an.contains("Answer sheet \u{2192}") && !an.contains("Answered") && bn.contains("Answered \u{00B7} open the answer sheet") && !bn.contains("Answer sheet \u{2192}"))
        #expect(a.links.contains("conn-reader:turn?a=sheet&v=abcd1234:1797000000") && b.links.contains("conn-reader:turn?a=sheet&v=abcd1234:1797000000"))
    }

    @Test func theBoxSurvivesTheBuildCacheAndAnOldFileReadsAsEmpty() {
        #expect(BuildCache.format == 10)   // slice Q3 added a style's card byte, pill byte and kern; parity slice Q8 a run's decoration, slice Q6 a style's row byte and slice Q3b its flex byte (each took 8 alone, so all together are 10)
        let t = turn(AskBoxTextTests.longReply(), asking(AskBoxTextTests.lines))
        let built = TurnTextMaker.make(t)
        let data = BuildCache.encode([built])
        let back = BuildCache.decode(data)["u1"]
        #expect(back?.text == built.text && back?.styles == built.styles && back?.runs == built.runs && back?.links == built.links && BuildCache.valid(back!))
        #expect(back?.styles.contains { $0.box && $0.boxTint } == true && back?.styles.contains { $0.box && !$0.boxTint } == false, "the tint is its own bit: a code box does not gain it")
        let code = TurnTextMaker.make(turn("```sh\nls\n```"))
        #expect(BuildCache.decode(BuildCache.encode([code]))["u1"]?.styles.contains { $0.box && !$0.boxTint && $0.para.tail > 0 } == true)
        var old = data; old.replaceSubrange(4..<8, with: [5, 0, 0, 0])
        #expect(BuildCache.decode(old).isEmpty, "a file of format 5 (no deco) is built again")
        #expect(TurnTextMaker.version.hasPrefix("l2c-"), "the text version moved with the box (each slice that changes the text bumps the number)")
    }

    @Test func aTurnWithAskingLinesIsKeptFoldedInTheCacheAndTheBoxIsThere() {
        let t = turn(AskBoxTextTests.longReply(), asking(AskBoxTextTests.lines))
        let (built, _) = TurnBuild.build([t], cached: [:], parallel: false)
        #expect(!boxText(built[0]).isEmpty)
        let (again, st) = TurnBuild.build([t], cached: [t.uid: built[0]], parallel: false)
        #expect(st.cached == 1 && again[0].text == built[0].text)
        let (opened, st2) = TurnBuild.build([t], cached: [t.uid: built[0]], open: [t.uid: ["reply"]], parallel: false)
        #expect(st2.built == 1 && boxText(opened[0]).isEmpty)
    }
}

#if os(macOS)
@Suite("Native reader: the two kinds of box", .serialized) @MainActor struct BoxKindTests {
    /// The box fragments TextKit lays out for an assembled text, as (code boxes, asks boxes): the layout delegate and the fragment's tint, with no view.
    func fragments(_ text: NSTextStorage) -> (code: Int, ask: Int) {
        let content = NSTextContentStorage()
        content.textStorage = text
        let layout = NSTextLayoutManager()
        let delegate = ReaderLayoutDelegate()
        layout.delegate = delegate
        layout.textContainer = NSTextContainer(size: CGSize(width: 400, height: 0))
        content.addTextLayoutManager(layout)
        var code = 0, ask = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { f in
            // Copy's line is the top slice of its code box, not a box of its own.
            if let box = f as? ReaderBoxFragment, !box.isHead { if box.tinted { ask += 1 } else { code += 1 } }
            return true
        }
        withExtendedLifetime(delegate) {}
        return (code, ask)
    }

    @Test func theParagraphAttributeAndTheFragmentTellAnAsksBoxFromACodeBox() throws {
        let asks = TurnTextMaker.make(turn(AskBoxTextTests.longReply(), uid: "a", asking(AskBoxTextTests.lines)))
        let code = TurnTextMaker.make(turn("Before\n\n```sh\nls\nls -la\n```\n\nAfter", uid: "c"))
        let c = ReaderController()
        c.install([asks, code])
        let text = c.storage.string as NSString
        let askAt = text.range(of: "Which of these ").location, codeAt = text.range(of: "ls -la").location
        #expect(askAt != NSNotFound && codeAt != NSNotFound)
        // The paragraph attribute says which box it is: the asks box 2, the code box 1 (what it was).
        #expect(c.storage.attribute(Styles.boxKey, at: askAt, effectiveRange: nil) as? Int == Styles.boxAsk)
        #expect(c.storage.attribute(Styles.boxKey, at: codeAt, effectiveRange: nil) as? Int == Styles.boxCode && Styles.boxCode == 1)
        // A code box's Copy takes the code of a code box only: nothing from inside the asks box.
        #expect(c.codeText(at: askAt) == nil && c.codeText(at: codeAt) == "ls\nls -la")
        // The layout delegate hands each paragraph its own kind of fragment: one tinted, one not, and nothing else is a box.
        let both = fragments(c.storage)
        #expect(both.code == 1 && both.ask == 1, "code=\(both.code) asks=\(both.ask)")
        let onlyCode = ReaderController()
        onlyCode.install([code])
        #expect(fragments(onlyCode.storage) == (1, 0))
        // The two boxes draw differently: the asks box is the page's yellow wash, the code box its grey (both are fills with no border since slice Q2).
        #expect(Styles.askBoxFill != Styles.boxFill)
    }
}

#endif

@Suite("Native reader: the Answer sheet button") struct SheetButtonTests {
    static let id = "abcd1234:1797000000"
    func sheetTurn(_ f: (inout [String: Any]) -> Void = { _ in }) -> Turn { turn("An answer.") { $0["sheet"] = Self.id; f(&$0) } }
    /// The line of the button under the asks box or the files (its words have no-break spaces, read as spaces here).
    func replyLine(_ t: TurnText) -> String { t.text.spaced.components(separatedBy: "\n").first { $0.hasPrefix("Answer") } ?? "" }

    @Test func theLinkIsTheButtonUnderTheBoxWithTheTurnsOwnSheet() {
        let t = TurnTextMaker.make(sheetTurn(asking()), buttons: TurnButton.sheetEntries)
        #expect(replyLine(t) == "Answer sheet \u{2192}" && t.links == ["conn-reader:turn?a=sheet&v=\(Self.id)"])
        // It reads back as the turn action D4 registers its handler for, with the id as its argument.
        #expect(URL(string: t.links[0]).flatMap(ReaderAction.init) == .turn("sheet", Self.id))
        let settled = TurnTextMaker.make(sheetTurn(asking { $0["ask_state"] = "settled" }), buttons: TurnButton.sheetEntries)
        #expect(replyLine(settled) == "Answered \u{00B7} open the answer sheet" && settled.links == t.links)
        // The page reads "settled" on a needs-you verdict only.
        let noVerdict = TurnTextMaker.make(sheetTurn { $0["verdict"] = "no-action"; $0["ask_state"] = "settled" }, buttons: TurnButton.sheetEntries)
        #expect(replyLine(noVerdict) == "Answer sheet \u{2192}")
        // A turn with no sheet has no link, and a sheet id the action could not carry draws no dead link.
        #expect(TurnTextMaker.make(turn("x"), buttons: TurnButton.sheetEntries).links.isEmpty)
        for bad in ["a b", "a/b", String(repeating: "z", count: 129), "caf\u{00E9}:1"] {
            #expect(TurnTextMaker.make(sheetTurn { $0["sheet"] = bad }, buttons: TurnButton.sheetEntries).links.isEmpty, "\(bad)")
        }
        // A turn with a sheet and no reply time still has the button.
        let untimed = TurnTextMaker.make(sheetTurn { $0["reply_at"] = nil }, buttons: TurnButton.sheetEntries)
        #expect(replyLine(untimed) == "Answer sheet \u{2192}")
        // Other buttons still work as they did: a fixed argument is still the argument when `argFor` is not given.
        let other = [TurnButton(name: "hide", arg: "reply", part: .reply, label: { _ in "Hide" })]
        #expect(TurnTextMaker.make(sheetTurn(), buttons: other).links == ["conn-reader:turn?a=hide&v=reply"])
    }

    @Test func bothPlatformsDrawTheLinkAfterTheReplyButton() {
        // The native sheet opens on the Mac and on the iPhone, so the button is in the list on both. D1's Reply comes first (it is on every reply), then the sheet.
        #expect(TurnButtons.all.filter { $0.name == "sheet" }.count == 2)
        #expect(TurnTextMaker.make(sheetTurn(asking())).links == ["conn-reader:turn?a=reply", "conn-reader:turn?a=sheet&v=\(Self.id)"])
        // Exactly one of the two entries shows for any turn.
        for f: (inout [String: Any]) -> Void in [{ _ in }, asking(), asking { $0["ask_state"] = "settled" }, { $0["verdict"] = "no-action" }] {
            #expect(TurnButton.sheetEntries.filter { $0.shows(sheetTurn(f)) }.count == 1)
        }
        #expect(TurnButton.sheetEntries.allSatisfy { !$0.shows(turn("x")) })
    }
}

@Suite("Native reader: the handler of the Answer sheet button", .serialized) @MainActor struct SheetHandlerTests {
    func folder(_ id: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-asksbox-\(UUID().uuidString)")
        let sheet = SheetEnv.sheet(at: 1_797_000_000, extra: ["session": "abcd1234-0000-4000-8000-000000000001"])
        try FakeReaderData.write([.init(id: id, pane: "pane", exchanges: FakeReaderData.exchanges(id: id, turns: 4, seed: 3), answerSheets: [sheet])], to: dir)
        return dir
    }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    /// A model with a conversation whose turns carry the sheet button, and the conversation's one answer sheet.
    func model() async throws -> (ReaderModel, String) {
        let m = ReaderModel(source: FolderReaderSource(folder: try folder("asksbox")), cacheDir: nil)
        m.show(session: "asksbox")
        try await until { m.phase == .ready && m.whole }
        let uids = m.controller.uids
        let id = SheetButtonTests.id
        let built = uids.map { uid in TurnTextMaker.make(turn("An answer.", uid: uid) { $0["sheet"] = id }, buttons: TurnButton.sheetEntries) }
        m.controller.install(built)
        return (m, "conn-reader:turn?a=sheet&v=\(id)")
    }

    @Test func aClickOpensTheNativeSheetWithTheLinksIdInTheConversationOnScreen() async throws {
        let (m, link) = try await model()
        #expect(!m.answerSheet.isOpen && m.answerSheet.host === m)
        let at = try #require(m.controller.offset(ofLink: link, inTurn: m.controller.uids[1]))
        #expect(m.controller.activate(link: link, atOffset: at))
        await m.answerSheet.opened()
        #expect(m.answerSheet.phase == .ready && m.answerSheet.openID == SheetButtonTests.id && m.answerSheet.current?.cards.map(\.key) == ["A1", "A2", "A3"])
    }

    @Test func aLinkWithNoIdOpensNothing() async throws {
        let (m, _) = try await model()
        #expect(m.controller.activate(link: "conn-reader:turn?a=sheet", atOffset: 0))
        #expect(!m.answerSheet.isOpen)
    }

    @Test func aClickTakesAnOpenStepSheetAway() async throws {
        let (m, link) = try await model()
        let withSteps = try #require(m.controller.uids.firstIndex { (m.turn($0)?.steps.count ?? 0) > 0 })
        m.openStep(0, atTurn: withSteps)
        #expect(m.sheet != nil)
        let at = try #require(m.controller.offset(ofLink: link, inTurn: m.controller.uids[0]))
        #expect(m.controller.activate(link: link, atOffset: at))
        #expect(m.sheet == nil && m.answerSheet.isOpen, "the cards that sit over the column are never open together")
        await m.answerSheet.opened()
    }

    @Test func showingAnotherConversationClosesTheSheet() async throws {
        let (m, link) = try await model()
        let at = try #require(m.controller.offset(ofLink: link, inTurn: m.controller.uids[0]))
        #expect(m.controller.activate(link: link, atOffset: at))
        await m.answerSheet.opened()
        #expect(m.answerSheet.isOpen)
        m.show(session: "another")
        #expect(!m.answerSheet.isOpen && m.answerSheet.current == nil)
    }

    @Test func aReaderWithNoBarOpensTheSheetToReadAndCopyOnly() async throws {
        let (m, link) = try await model()
        #expect(m.bar == nil)
        let at = try #require(m.controller.offset(ofLink: link, inTurn: m.controller.uids[0]))
        #expect(m.controller.activate(link: link, atOffset: at))
        await m.answerSheet.opened()
        m.answerSheet.fill()
        #expect(m.answerSheet.phase == .ready && !m.answerSheet.canSend && m.answerSheet.sendReason?.hasPrefix("This reader has no way to send") == true)
    }

    @Test func aSliceThatRegistersTheNameTakesTheHandlerOver() async throws {
        let (m, link) = try await model()
        var native: [TurnAction] = []
        m.register(turnAction: "sheet") { native.append($0) }
        let at = try #require(m.controller.offset(ofLink: link, inTurn: m.controller.uids[2]))
        #expect(m.controller.activate(link: link, atOffset: at))
        #expect(!m.answerSheet.isOpen && native == [TurnAction(name: "sheet", arg: SheetButtonTests.id, uid: m.controller.uids[2], index: 2)])
    }
}
