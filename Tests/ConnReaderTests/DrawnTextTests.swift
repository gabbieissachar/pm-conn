#if os(macOS)
import Testing
import AppKit
@testable import ConnReader

/// What the reader reads about its window (its top line, the turns in it) is what is drawn there. TextKit 2 places only what its viewport holds, so
/// text laid out above the window keeps places of its own, which can be the window's heights or lie below them.
@Suite("Native reader: readings are of what is drawn") @MainActor struct DrawnTextTests {
    func built(_ i: Int, words: Int, open: Set<String> = []) -> TurnText {
        let reply = (0..<words).map { "w\($0 % 13)" }.joined(separator: " ")
        return TurnTextMaker.make(Turn(uid: "t\(i)", message: "Ask \(i)", reply: reply, verdict: "no-action"), open: open)
    }

    /// 400 turns of very uneven length, so TextKit's guess for what it has not laid out is far off; the last one open and many windows tall. The window is at its end.
    func reader() -> ReaderController {
        let c = ReaderController()
        c.container.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
        c.install((0..<399).map { built($0, words: $0 % 7 == 0 ? 900 : ($0 % 3 == 0 ? 3 : 40)) } + [built(399, words: 3000, open: ["reply"])])
        c.scrollToBottom(); c.settle()
        return c
    }

    /// Lays text out, as a search's matches, a jump's candidates or a fold far up do.
    func layOut(_ c: ReaderController, from a: Int, to b: Int) throws {
        let tlm = try #require(c.textView?.textLayoutManager), tcs = try #require(c.contentStorage)
        let start = try #require(tcs.location(tcs.documentRange.location, offsetBy: a)), end = try #require(tcs.location(tcs.documentRange.location, offsetBy: b))
        tlm.ensureLayout(for: try #require(NSTextRange(location: start, end: end)))
    }

    /// The line at the window's top and where it is drawn, read from its own fragment: not from the measure a put-back scrolls by.
    func topLine(_ c: ReaderController) throws -> (offset: Int, y: CGFloat) {
        let offset = try #require(c.offset(atY: c.scrollY + 1))
        return (offset, c.y(ofOffset: offset) - c.scrollY)
    }

    /// Where the viewport's first fragment is in the window: what a person sees at its top.
    func firstDrawn(_ c: ReaderController) throws -> CGFloat {
        let tlm = try #require(c.textView?.textLayoutManager)
        let start = try #require(tlm.textViewportLayoutController.viewportRange?.location)
        return try #require(tlm.textLayoutFragment(for: start)).layoutFragmentFrame.minY - c.scrollY
    }

    /// Laying out text above the window moves what is in it, so a reading lays none out.
    @Test func readingTextThatWasNeverLaidOutMovesNothingInTheWindow() throws {
        let c = ReaderController()
        c.container.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
        c.install((0..<3000).map { built($0, words: ($0 * 37) % 190) })
        c.scrollToBottom(); c.settle()
        // A jump far up: only what the window shows there is laid out, so the turn at its top was never laid out from its start.
        for target in [1500, 1501, 1502, 1503, 1504, 1505] {
            c.scrollToTurn(uid: "t\(target)"); c.settle()
            c.setScrollY(c.scrollY - 40); c.settle()
            let first = try firstDrawn(c), line = try topLine(c)
            _ = c.anchor()
            for i in (target - 4)...target { _ = c.turnTop(uid: "t\(i)") }
            let firstAfter = try firstDrawn(c)
            #expect(abs(firstAfter - first) < 1, "the window's first fragment moved from \(first) to \(firstAfter)")
            let lineAfter = try topLine(c)
            #expect(lineAfter.offset == line.offset && abs(lineAfter.y - line.y) < 1, "line \(line) then \(lineAfter)")
        }
    }

    @Test func textLaidOutAboveTheWindowChangesNothingThatIsReadThere() throws {
        let c = reader()
        let before = try #require(c.anchor()), shown = try #require(c.visibleTurns()), top = try #require(c.turnTop(uid: "t399"))
        // The turn at the window's top starts well above the window, so how far in the window is comes from text outside it.
        #expect(before.uid == "t399" && before.dy > c.viewportHeight && shown.upperBound == 399)
        // Everything above from turn 300, and the start of the open turn itself.
        try layOut(c, from: c.turnStarts[300], to: c.turnStarts[399] + 400)
        let after = try #require(c.anchor())
        #expect(after.uid == before.uid)
        #expect(abs(after.dy - before.dy) < 1, "dy \(before.dy) then \(after.dy)")
        #expect(c.visibleTurns() == shown)
        let topAfter = try #require(c.turnTop(uid: "t399"))
        #expect(abs(topAfter - top) < 1, "top \(top) then \(topAfter)")
    }

    /// The same state, then the open turn is put in again and the window put back, as a fold, a mark and a wake-up row do: at the end and part way up the turn.
    @Test(arguments: [0, 2000]) func theTopLineStaysWhenTheTurnIsPutInAgain(_ up: Int) throws {
        let c = reader()
        c.setScrollY(c.scrollY - CGFloat(up))
        c.settle()
        let shown = try #require(c.visibleTurns()), top = try #require(c.turnTop(uid: "t399")), line = try topLine(c)
        try layOut(c, from: c.turnStarts[300], to: c.turnStarts[399] + 400)
        let a = try #require(c.anchor())
        #expect(a.uid == "t399" && abs(a.dy + top) < 1, "\(a.uid) dy \(a.dy) top \(top)")
        c.replaceTurn(at: 399, with: built(399, words: 3000, open: ["reply"]))
        c.restore(a)
        c.settle()
        let lineAfter = try topLine(c)
        #expect(lineAfter.offset == line.offset && abs(lineAfter.y - line.y) < 1, "line \(line) then \(lineAfter)")
        #expect(c.visibleTurns() == shown)
        let topAfter = try #require(c.turnTop(uid: "t399"))
        #expect(abs(topAfter - top) < 1, "top \(top) then \(topAfter)")
    }

    /// The turn at the top is not the one put in again: the newest reply's fold, with the window's top still in the turn before it.
    @Test func theTopLineStaysWhenTheNextTurnIsPutInAgain() throws {
        let c = reader()
        let words = (0..<3000).map { "w\($0 % 13)" }.joined(separator: " ")
        c.append([TurnTextMaker.make(Turn(uid: "t400", message: "Ask 400", reply: words, verdict: "no-action"), open: [])])
        c.scrollToBottom(); c.settle()
        c.setScrollY(c.scrollY - 600)
        c.settle()
        let shown = try #require(c.visibleTurns()), top = try #require(c.turnTop(uid: "t399")), line = try topLine(c)
        try layOut(c, from: c.turnStarts[300], to: c.turnStarts[399] + 400)
        let a = try #require(c.anchor())
        #expect(a.uid == "t399" && abs(a.dy + top) < 1, "\(a.uid) dy \(a.dy) top \(top)")
        c.replaceTurn(at: 400, with: built(400, words: 40))
        c.restore(a)
        c.settle()
        let lineAfter = try topLine(c)
        #expect(lineAfter.offset == line.offset && abs(lineAfter.y - line.y) < 1, "line \(line) then \(lineAfter)")
        let topAfter = try #require(c.turnTop(uid: "t399"))
        #expect(abs(topAfter - top) < 1, "top \(top) then \(topAfter)")
        #expect(c.visibleTurns()?.lowerBound == shown.lowerBound)
    }

    /// The window follows the end and a reply below its top line opens: nothing moves, so the window is not at the end any more, and a later update must not throw it there.
    @Test func openingAReplyBelowTheTopLineStopsFollowing() throws {
        let c = reader()
        c.append([built(400, words: 3)])
        c.scrollToBottom(); c.settle()
        let a = try #require(c.anchor()), line = try topLine(c)
        #expect(a.uid == "t399" && c.followsEnd)
        c.replaceTurn(at: 400, with: built(400, words: 3000, open: ["reply"]))
        c.restore(a)
        c.settle()
        #expect(!c.isAtBottom && !c.followsEnd)
        let lineAfter = try topLine(c)
        #expect(lineAfter.offset == line.offset && abs(lineAfter.y - line.y) < 1, "line \(line) then \(lineAfter)")
    }

    /// The turn at the window's top can start in text that was never laid out: after a follow the iPhone holds only what it shows. TextKit's own place for that start is then a guess (118,000 points
    /// off in the iPhone check, so a fold on the newest reply threw the window 325 replies up). The window is put back by the paragraph at its top, which is drawn, also when the turn
    /// comes again with other words above that paragraph.
    @Test(arguments: [false, true]) func theTopLineStaysWhenItsTurnStartsInTextNeverLaidOut(_ longerAbove: Bool) throws {
        let c = ReaderController()
        c.container.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
        // Turn 200 is many short paragraphs, each with words of its own.
        let long = (0..<200).map { p in "p\(p) " + (0..<20).map { "w\($0 % 13)" }.joined(separator: " ") }.joined(separator: "\n\n")
        func turn200(_ message: String) -> TurnText { TurnTextMaker.make(Turn(uid: "t200", message: message, reply: long, verdict: "no-action"), open: ["reply"]) }
        c.install((0..<400).map { $0 == 200 ? turn200("Ask 200") : built($0, words: $0 % 7 == 0 ? 900 : 40) })
        func paragraph(at offset: Int) -> String {
            let text = c.storage.string as NSString
            return text.substring(with: text.paragraphRange(for: NSRange(location: offset, length: 0)))
        }
        // Far into a long turn that nothing has shown yet.
        c.jump(to: c.turnStarts[200] + 8000, dy: 0); c.settle()
        let line = try topLine(c), words = paragraph(at: line.offset)
        #expect(c.turnIndex(atOffset: line.offset) == 200 && words.hasPrefix("p"), "\(words.prefix(20))")
        let a = try #require(c.anchor())
        #expect(a.uid == "t200")
        #expect(!a.measured && a.into > 0, "the turn's start could be placed: this test has lost its case")
        if longerAbove {
            // The turn itself comes again with more above the top paragraph, as a chip's or a pin's new word does.
            c.replaceTurn(at: 200, with: turn200("Ask 200, with a few more words above"))
        } else {
            // The next turn is put in again, as a fold does, and TextKit then lays out the text above the window: what its guess stood for moves.
            c.replaceTurn(at: 201, with: built(201, words: 3000, open: ["reply"]))
            try layOut(c, from: c.turnStarts[200], to: line.offset)
        }
        c.restore(a)
        c.settle()
        let after = try topLine(c), shown = paragraph(at: after.offset)
        #expect(shown == words && abs(after.y - line.y) < 1, "\(words.prefix(6)) at \(line.y) then \(shown.prefix(6)) at \(after.y)")
        // And the looks that follow a put-back find nothing left to correct.
        let off = try #require(c.drift(from: a))
        #expect(abs(off) < 1, "drift \(off)")
    }

    /// The turn at the top got shorter than the depth the anchor was read at ("Show less" near the end): the window stops at the end. The place past it is not asked for again and again.
    @Test func aPutBackPastTheEndStopsAtTheEnd() throws {
        let c = reader()
        let a = try #require(c.anchor())
        #expect(a.measured)
        // The window is told it is at the end once for each scroll that leaves it there.
        var scrolls = 0
        c.onEnd = { scrolls += 1 }
        c.restore(ReaderAnchor(uid: a.uid, dy: a.dy + 10_000, measured: true))
        #expect(c.isAtBottom && c.followsEnd)
        #expect(scrolls <= 2, "\(scrolls) scrolls")
    }
}
#endif
