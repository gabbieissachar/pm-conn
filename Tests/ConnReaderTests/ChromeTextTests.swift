import Testing
import Foundation
@testable import ConnReader

/// What slice B's chrome makes of a turn: tags, folds, code boxes, pictures, file links, tool steps and messages. Built text only (no view).
@Suite("Native reader: the turn's chrome") struct ChromeTextTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }

    /// Each run of a built turn with its text, link and style.
    func runs(_ t: TurnText) -> [(text: String, link: String?, style: StyleKey)] {
        let ns = t.text as NSString
        var at = 0
        return t.runs.map { r in
            defer { at += Int(r.length) }
            return (ns.substring(with: NSRange(location: at, length: Int(r.length))), r.link >= 0 ? t.links[Int(r.link)] : nil, t.styles[Int(r.style)])
        }
    }
    func linked(_ t: TurnText, _ action: ReaderAction) -> [String] { runs(t).filter { $0.link == action.link }.map(\.text) }
    func turn(_ reply: String, _ f: (inout [String: Any]) -> Void = { _ in }) -> Turn {
        var o: [String: Any] = ["uid": "u1", "label": "You", "input": "hi", "reply": reply]
        f(&o)
        return try! LiveConversation.decode(try! JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
    }

    // MARK: Folds

    @Test func aReplyOverNinetyWordsIsClippedBehindALineAndOpensWithShowLess() {
        let reply = [words(200, "a"), words(200, "b"), words(200, "c")].joined(separator: "\n\n")
        let t = turn(reply)
        #expect(t.replyWords == 600)
        let folded = TurnTextMaker.make(t).clipped(width: 600)
        #expect(folded.text.contains("a1 ") && !folded.text.contains("c200"))
        #expect(linked(folded, .toggle("reply")) == ["Show full reply (600 words)"])
        #expect(!folded.opened)
        let open = TurnTextMaker.make(t, open: ["reply"])
        #expect(open.text.contains("c200") && open.opened)
        #expect(linked(open, .toggle("reply")) == ["Show less"])
        // Folding again gives the folded text back, exactly.
        #expect(TurnTextMaker.make(t, open: []).clipped(width: 600).text == folded.text)
    }

    @Test func theLimitIsNinetyWordsExactly() {
        #expect(!TurnTextMaker.make(turn(words(90))).text.contains("Show full"))
        #expect(linked(TurnTextMaker.make(turn(words(91))), .toggle("reply")) == ["Show full reply (91 words)"])
    }

    @Test func aReplyThatAsksYouSomethingStillOpenFoldsLikeAnyOther() {
        // Slice C4 replaced slice B's rule that an asking reply is never folded: the box over the fold (`AskBoxTests`) keeps its question in view.
        let long = words(200)
        #expect(TurnTextMaker.make(turn(long) { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" }).text.contains("Show full reply (200 words)"))
        #expect(TurnTextMaker.make(turn(long) { $0["verdict"] = "needs-you" }).text.contains("Show full reply (200 words)"), "no ask state reads as open")
        #expect(TurnTextMaker.make(turn(long) { $0["verdict"] = "needs-you"; $0["ask_state"] = "settled" }).text.contains("Show full reply (200 words)"))
        #expect(TurnTextMaker.make(turn(long) { $0["verdict"] = "no-action" }).text.contains("Show full reply"))
        // With no asking line and no sheet there is nothing for a box to list, so the text is the same fold as any reply's.
        #expect(!TurnTextMaker.make(turn(long) { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" }).styles.contains { $0.boxTint })
    }

    // MARK: Tags

    @Test func theHeaderCarriesTheTagsThePageDraws() {
        func chips(_ f: @escaping (inout [String: Any]) -> Void) -> [String] { TurnTags.chips(turn("r", f)).map(\.text) }
        #expect(chips { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" } == ["Needs you"])
        #expect(chips { $0["verdict"] = "needs-you" } == ["Needs you"])
        #expect(chips { $0["verdict"] = "needs-you"; $0["ask_state"] = "quiet" } == ["Asked"])
        #expect(chips { $0["verdict"] = "needs-you"; $0["ask_state"] = "settled" } == ["Answered"])
        #expect(chips { $0["verdict"] = "needs-you"; $0["ask_state"] = "settled"; $0["settled_by"] = "chat"; $0["typed"] = ["id": "r"] } == ["Answered in chat", "Typed ask"])
        #expect(chips { $0["verdict"] = "no-action" } == [])
        #expect(chips { $0["verdict"] = "none"; $0["answered_below"] = true } == ["Answered below"])
        #expect(chips { $0["verdict"] = "none" } == ["No reply"])
        #expect(chips { $0["verdict"] = "none"; $0["reminder_lines"] = [4] } == ["No reply", "Reminds you of open items"])
        #expect(chips { $0["verdict"] = "needs-you"; $0["reminder_lines"] = [4] } == ["Needs you"], "a reply that needs you does not also remind")
        // In the text: a tinted label after the time, in the header paragraph.
        let t = TurnTextMaker.make(turn("r") { $0["verdict"] = "needs-you"; $0["at"] = 1_796_000_000.0 })
        let tag = runs(t).first { $0.style.tag == .needs }
        #expect(tag?.text == "\u{00A0}Needs you\u{00A0}" && tag?.style.color == .ask)   // slice Q2: yellow, the page's own; red is for failures
        #expect(t.text.hasPrefix("You  "))
    }

    // MARK: Code boxes, pictures, links

    @Test func aCodeBlockIsOneBoxWithItsLanguageAndCopy() {
        let t = TurnTextMaker.make(turn("Before\n\n```swift\nlet a = 1\nprint(a)\n```\n\nAfter"))
        let box = runs(t).filter { $0.style.box }
        #expect(box.map(\.text).joined() == "Copy\nlet a = 1\u{2028}print(a)\n", "Copy's line, then the code as one paragraph: its lines are joined by the line separator")
        #expect(t.links.contains("swift"), "the language is kept for the drawing of the box, not as text")
        #expect(box.allSatisfy { $0.style.para.tail > 0 && $0.style.para.indent > 0 })
        #expect(linked(t, .copyCode) == ["Copy"])
        #expect(!runs(t).contains { !$0.style.box && $0.text.contains("let a") })
        // No language: the box still has Copy.
        let plain = TurnTextMaker.make(turn("```\nx\n```"))
        #expect(runs(plain).filter { $0.style.box }.map(\.text).joined() == "Copy\nx\n")
        // An empty box (the parser may give none) and a Windows line ending.
        #expect(BuildCache.valid(TurnTextMaker.make(turn("```\n```"))))
        #expect(runs(TurnTextMaker.make(turn("```\na\r\nb\n```"))).filter { $0.style.box }.map(\.text).joined().contains("a\u{2028}b"))
    }

    /// The links the turn's words make, without the per-turn buttons' (Reply, from slice D1).
    func contentLinks(_ t: TurnText) -> [String] { t.links.filter { !$0.hasPrefix("conn-reader:turn") } }

    @Test func aPictureIsItsDescriptionAsALinkAndNothingIsFetched() {
        let t = TurnTextMaker.make(turn("![A diagram of the cache](https://example.com/cache.png) and ![A local picture](images/local.png) and ![](https://example.com/x.png)"))
        #expect(!t.text.contains("[image:") && !t.text.contains("Picture"))
        #expect(t.text.contains("A diagram of the cache and A local picture and image"), "a picture with no description is the word image")
        #expect(linked(t, .copyCode).isEmpty)
        #expect(runs(t).filter { $0.link == "https://example.com/cache.png" }.map(\.text) == ["A diagram of the cache"])
        #expect(runs(t).filter { $0.link == "https://example.com/x.png" }.map(\.text) == ["image"])
        // A local address is kept for the hover, and the run is marked so it is never made a link.
        #expect(zip(runs(t), t.runs).filter { $0.0.link == "images/local.png" }.map { $0.1.deco } == [[.dotted, .note]])
        let built = Assembler.assemble([t]).text
        let at = (built.string as NSString).range(of: "A local picture").location
        #expect(built.attribute(.link, at: at, effectiveRange: nil) == nil)
    }

    @Test func anAbsoluteFilePathIsAFileLinkInProseAndInACodeSpan() {
        let t = TurnTextMaker.make(turn("The plan is at /Users/me/work/plan.md and `/tmp/notes.md` and the data in /tmp/rows.csv, `/tmp/x.tsv` too, but `cat /tmp/x.md` is a command, `/clear` is not a file, docs/readme.md is relative and https://example.com/a.md stays."))
        #expect(linked(t, .file("/Users/me/work/plan.md")) == ["/Users/me/work/plan.md"])
        #expect(linked(t, .file("/tmp/notes.md")) == ["/tmp/notes.md"])
        #expect(linked(t, .file("/tmp/rows.csv")) == ["/tmp/rows.csv"] && linked(t, .file("/tmp/x.tsv")) == ["/tmp/x.tsv"])
        #expect(t.links.filter { $0.hasPrefix("conn-reader:file") }.count == 4, "a command that holds a path, a slash command, a relative path and a web address are left alone")
        #expect(t.links.contains("https://example.com/a.md"))
    }

    @Test func aPathTheReadersLinkWouldRefuseIsNotMadeALink() {
        // Over PATH_MAX, or holding a control character: the reader's own link cannot carry it, so no link is made (review finding 2).
        let long = "/" + String(repeating: "a", count: 1100) + ".md"
        let tab = TurnTextMaker.make(turn("Here is `/tmp/a\tb.md` in a code span."))
        let over = TurnTextMaker.make(turn("Look at \(long) now, and at `\(long)`."))
        #expect(contentLinks(tab).isEmpty && contentLinks(over).isEmpty, "links=\(contentLinks(tab).count + contentLinks(over).count)")
        #expect(FileRefs.scan(long).isEmpty && FileRefs.whole(long) == nil && FileRefs.whole("/tmp/a\tb.md") == nil)
        // Every file link the text maker does make reads back as a file action.
        let ok = TurnTextMaker.make(turn("See /tmp/plan.md and `/tmp/b c/notes.md`."))
        #expect(contentLinks(ok).count == 2 && contentLinks(ok).allSatisfy { URL(string: $0).flatMap(ReaderAction.init) != nil })
    }

    @Test func aVeryLongCodeLineAndAnUnterminatedFenceStayValidBoxes() {
        let line = String(repeating: "x", count: 5000)
        let long = TurnTextMaker.make(turn("```sh\n\(line)\n```\n\nafter"))
        #expect(BuildCache.valid(long) && long.text.contains(line))
        #expect(runs(long).filter { $0.style.box }.map(\.text).joined() == "Copy\n\(line)\n", "the line whole")
        // A fence that is never closed: the parser takes the rest of the reply as its code, and the box is still one valid paragraph.
        let open = TurnTextMaker.make(turn("Before\n\n```swift\nlet a = 1\nlet b = 2"))
        #expect(BuildCache.valid(open) && open.text.contains("let a = 1") && open.text.contains("let b = 2") && !open.text.contains("```"))
        let box = runs(open).filter { $0.style.box }.map(\.text).joined()
        #expect(box.hasPrefix("Copy\n") && box.contains("let a = 1\u{2028}let b = 2"))
        // The cache round-trips both.
        let back = BuildCache.decode(BuildCache.encode([long]))
        #expect(back["u1"]?.text == long.text)
    }

    // MARK: Tool steps and messages

    func steps(_ n: Int, failed: Int = 0, edited: Int = 0, o: Int = 0) -> [[String: Any]] {
        (0..<n).map { i in
            var s: [String: Any] = ["k": i < edited ? "edited" : "ran", "s": "step \(i) summary", "o": o]
            if i < edited { s["p"] = "/r/f\(i).swift"; s["a"] = 2; s["r"] = 1 }
            if i >= n - failed { s["f"] = true }
            return s
        }
    }

    @Test func aRunOfStepsIsOneFoldedRowThatOpensToTenRowsAndNMore() {
        let t = turn("Done.") { $0["steps"] = steps(12, failed: 1, edited: 1) }
        let closed = TurnTextMaker.make(t)
        #expect(closed.text.contains("\u{25B6}\u{FE0E} 12 steps · edited 1 file · 1 failed") && !closed.text.contains("step 0 summary"))
        #expect(Array(linked(closed, .toggle("run:0")).prefix(2)) == ["\u{25B6}\u{FE0E} ", "12 steps · edited 1 file"])
        #expect(zip(runs(closed), closed.runs).filter { $0.0.text == "12 steps · edited 1 file" }.map { $0.1.deco } == [[.underline, .wide]], "the words are underlined, the chevron is not")
        let open = TurnTextMaker.make(t, open: ["run:0"])
        #expect(open.text.contains("\u{25BC}\u{FE0E} 12 steps") && open.text.contains("step 9 summary") && !open.text.contains("step 10 summary"))
        #expect(open.text.contains("Edited\tstep 0 summary\u{FFFC}+2 \u{2212}1") && open.text.contains("failed"))
        #expect(linked(open, .toggle("run:0:all")) == ["2 more steps"])
        // Each step row is a link of the reader's own that names its step: a click opens the step's sheet.
        let rows = open.text.components(separatedBy: "\n").filter { $0.hasPrefix("Ran\t") || $0.hasPrefix("Edited\t") }
        #expect(rows.count == 10)
        // The rows are one bordered list: the first opens it, the tenth closes it, the failed one is marked.
        let decos = runs(open).indices.filter { open.runs[$0].deco.contains(.row) }.map { open.runs[$0].deco }
        #expect(decos.first?.contains(.first) == true && decos.last?.contains(.last) == true)
        #expect((0..<10).allSatisfy { !linked(open, .step($0)).isEmpty && linked(open, .step($0)).joined().contains("step \($0) summary") })
        #expect(linked(open, .step(11)).isEmpty, "the steps behind \"N more\" have no row yet")
        let all = TurnTextMaker.make(t, open: ["run:0", "run:0:all"])
        #expect(!linked(all, .step(11)).isEmpty)
        #expect(all.text.contains("step 11 summary") && !all.text.contains("more steps"))
    }

    @Test func messagesSitBetweenTheRunsAndOlderOnesFoldBehindACount() {
        let notes = (1...10).map { "message \($0)" }
        let t = turn("") { $0["narration"] = notes; $0["steps"] = (0..<10).map { ["k": "ran", "s": "s\($0)", "o": $0 + 1] } }
        let closed = TurnTextMaker.make(t)
        #expect(linked(closed, .toggle("earlier")) == ["2 earlier messages"])
        #expect(!closed.text.contains("message 1\n") && !closed.text.contains("message 2\n") && closed.text.contains("message 3") && closed.text.contains("message 10"))
        let open = TurnTextMaker.make(t, open: ["earlier"])
        #expect(open.text.contains("message 1\n") && open.text.contains("message 2\n"))
        #expect(linked(open, .toggle("earlier")) == ["Hide earlier messages"])
        // A long message folds like a reply.
        let long = turn("") { $0["narration"] = [words(120)]; $0["steps"] = [["k": "ran", "s": "x", "o": 1]] }
        #expect(linked(TurnTextMaker.make(long), .toggle("note:0")) == ["Show full message (120 words)"])
        #expect(TurnTextMaker.make(long, open: ["note:0"]).text.contains("w120"))
    }

    @Test func anObjectThatKeptOnlyACountOfCallsSaysSo() {
        let t = turn("ok") { $0["tools"] = 4 }
        #expect(TurnTextMaker.make(t).text.contains("4 tool steps"))
        #expect(!TurnTextMaker.make(turn("ok")).text.contains("tool step"))
    }

    @Test func aStoppedTurnSaysSo() {
        #expect(TurnTextMaker.make(turn("part") { $0["stopped"] = true }).text.contains("Stopped before it finished."))
    }

    // MARK: The page's looks (parity slice Q8)

    @Test func aListHasThePagesMarkersAndIndent() {
        let t = TurnTextMaker.make(turn("- one\n  - two\n    - three\n      - four\n\n1. first\n2. second\n\n- [ ] open\n- [x] done"))
        for line in ["\u{2022}\tone", "\u{25E6}\ttwo", "\u{25AA}\tthree", "\u{25AA}\tfour", "1.\tfirst", "2.\tsecond", "\u{2610}\topen", "\u{2611}\tdone"] {
            #expect(t.text.contains(line), "\(line)")
        }
        let indents = runs(t).filter { $0.text == "one" || $0.text == "two" }.map { $0.style.para.head }
        // 1.5 em of the 16 pt body for each level, from where the reply card's words start (the card keeps them in from its border, slice Q3).
        let card = Float(CardLook.metrics(.reply).indent)
        #expect(indents == [24 + card, 48 + card], "card=\(card)")
        let loose = TurnTextMaker.make(turn("1. one\n\n   more of one\n\n2. two\nstill two")).text
        #expect(loose.contains("1.\tone\n\tmore of one\n2.\ttwo\u{2028}still two\n"), "one marker an item, and a break inside it stays in its paragraph")
    }

    @Test func aQuoteIsOneParagraphWithARule() {
        let t = TurnTextMaker.make(turn("> first line\n> second line\n>\n> third"))
        #expect(t.text.contains("first line\u{2028}second line\u{2028}\u{2028}third\n"))
        #expect(zip(runs(t), t.runs).filter { $0.0.text.contains("first line") }.allSatisfy { $0.1.deco.contains(.quote) })
    }

    @Test func everythingInsideAQuoteHasItsRuleAndIsMuted() {
        let t = TurnTextMaker.make(turn("> ## Head\n>\n> - item\n>\n> ```\n> code\n> ```\n>\n> | a |\n> |---|\n> | b |\n\nafter"))
        let drawn = zip(runs(t), t.runs)
        for word in ["Head", "item", "code", "\u{FFFC}"] {
            let found = drawn.filter { $0.0.text.contains(word) }
            #expect(!found.isEmpty && found.allSatisfy { $0.1.deco.contains(.quote) && $0.0.style.color != .label && $0.0.style.para.indent >= 12 }, "\(word)")
        }
        #expect(drawn.filter { $0.0.text.contains("after") }.allSatisfy { !$0.1.deco.contains(.quote) && $0.0.style.color == .label })
    }

    @Test func yourMessageFoldsAtAHundredAndTwentyWords() {
        #expect(!TurnTextMaker.make(turn("ok") { $0["input"] = words(120, "m") }).text.contains("Show all"))
        let t = turn("ok") { $0["input"] = words(300, "m") + "\n" + words(300, "n") }
        let folded = TurnTextMaker.make(t).clipped(width: 600)
        #expect(folded.text.contains("m1 ") && !folded.text.contains("n300"))
        #expect(linked(folded, .toggle("message")) == ["Show all (600 words)"])
        #expect(!folded.runs.contains { $0.deco.contains(.fade) }, "the page draws no fade on a message")
        let open = TurnTextMaker.make(t, open: ["message"])
        #expect(open.text.contains("n300") && linked(open, .toggle("message")) == ["Show less"])
        #expect(OpenKeys.isFold("message"))
    }

    @Test func theEdgeCuesFollowTheScrollPosition() {
        let wide = { (x: CGFloat) in TableCue.edges(content: CGRect(x: x, y: 0, width: 500, height: 40), width: 300) }
        let start = wide(0), middle = wide(-100), end = wide(-200)
        #expect(!start.left && start.right)
        #expect(middle.left && middle.right)
        #expect(end.left && !end.right)
        let fits = TableCue.edges(content: CGRect(x: 0, y: 0, width: 300, height: 40), width: 300)
        #expect(!fits.left && !fits.right)
        let table = TableModel(header: [[Inline(text: "a")], [Inline(text: "b")]], rows: [[[Inline(text: "1")], [Inline(text: "2")]]])
        #expect(abs(table.stretched(to: 600).widths.reduce(0, +) + 4 * TableModel.padX + 1 - 600) < 0.01, "a narrow table fills its box")
        #expect(table.stretched(to: 0).widths == table.layout.widths)
    }

    @Test func aStretchedTablesRowsAreAsTallAsTheirWordsAtTheFilledWidths() {
        func table(_ second: String) -> TableModel { TableModel(header: [[Inline(text: "key")], [Inline(text: "about")]], rows: [[[Inline(text: "k")], [Inline(text: second)]]]) }
        let long = table(words(12, "description")), short = table("d")
        #expect(long.layout.heights[1] > short.layout.heights[1], "at its own width the long cell wraps")
        #expect(long.stretched(to: 2000).heights == short.layout.heights, "filled, it is one line")
    }

    // MARK: Cache

    @Test func theBuildCacheKeepsFoldedTurnsWithTheirTagsAndBoxesAndNothingOpened() {
        let t = turn(words(120), { $0["verdict"] = "needs-you"; $0["ask_state"] = "settled"; $0["steps"] = steps(3) })
        let folded = TurnTextMaker.make(t), open = TurnTextMaker.make(t, open: ["reply"])
        let data = BuildCache.encode([folded, open])
        let back = BuildCache.decode(data)
        #expect(back.count == 1, "the opened variant is not kept (it has the same id, so only one could be)")
        let b = back["u1"]
        #expect(b?.text == folded.text && b?.styles == folded.styles && b?.links == folded.links && b?.runs == folded.runs && b?.opened == false)
        #expect(b?.styles.contains { $0.tag == .answered } == true)
        // A box's style (its flag and its tail indent) round-trips too.
        let boxed = TurnTextMaker.make(turn("```sh\nls\n```"))
        #expect(BuildCache.decode(BuildCache.encode([boxed]))["u1"]?.styles.contains { $0.box && $0.para.tail > 0 } == true)
        #expect(BuildCache.encode([open]).count < data.count, "an opened turn alone writes no turn")
        // A file of the older format reads as empty: every turn is built again.
        var old = data; old.replaceSubrange(4..<8, with: [3, 0, 0, 0])
        #expect(BuildCache.decode(old).isEmpty)
    }

    @Test func aTurnWithPartsOpenIsBuiltAgainAndNeverTakenFromTheCache() {
        let t = turn(words(120))
        let (cachedBuild, _) = TurnBuild.build([t], cached: [:])
        let cache = [t.uid: cachedBuild[0]]
        let (same, st1) = TurnBuild.build([t], cached: cache)
        #expect(st1.cached == 1 && same[0].text == cachedBuild[0].text)
        let (opened, st2) = TurnBuild.build([t], cached: cache, open: [t.uid: ["reply"]])
        #expect(st2.built == 1 && st2.cached == 0 && opened[0].opened && opened[0].text.contains("w120"))
    }
}
