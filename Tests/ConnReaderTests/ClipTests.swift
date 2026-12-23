import Testing
import Foundation
@testable import ConnReader

/// How much of a long text shows: 13.5 em of it at the column's width, as the page's `.clip`. The words and rows that fit depend on the
/// fonts, so these hold what is true at any width: what is first stays, what is far past the height is hidden, and nothing is lost.
@Suite("Native reader: how much of a long text shows") struct ClipTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }
    func reply(_ text: String) -> Turn { Turn(uid: "u", reply: text) }
    func shown(_ t: Turn, width: CGFloat = 600) -> TurnText { TurnTextMaker.make(t).clipped(width: width) }
    func faded(_ t: TurnText) -> String {
        let ns = t.text as NSString
        var at = 0, out = ""
        for r in t.runs {
            if r.deco.contains(.fade) { out += ns.substring(with: NSRange(location: at, length: Int(r.length))) }
            at += Int(r.length)
        }
        return out
    }
    /// The rows of the table the text draws (a cut turn's `tables` still holds the whole one).
    func drawnTable(_ t: TurnText) -> TableModel? { t.runs.first { $0.table >= 0 }.map { t.tables[Int($0.table)] } }
    func valid(_ t: TurnText) -> Bool { t.runs.reduce(0) { $0 + Int($1.length) } == t.text.utf16.count && t.length == t.text.utf16.count }

    @Test func aLongReplyIsCutByHeightSoANarrowerColumnShowsFewerWords() {
        let t = reply(words(600))
        let wide = shown(t), narrow = shown(t, width: 300)
        for x in [wide, narrow] {
            #expect(x.text.contains("w1 w2 ") && !x.text.contains("w600") && x.text.contains("Show full reply (600 words)") && valid(x))
        }
        #expect(narrow.length < wide.length)
        let open = TurnTextMaker.make(t, open: ["reply"]).clipped(width: 300)
        #expect(open.text.contains("w600") && open.text.contains("Show less") && faded(open).isEmpty)
    }

    @Test func aReplyOverTheWordLimitThatFitsTheHeightShowsWholeWithItsLine() {
        let x = shown(reply(words(91)))
        #expect(x.text.contains("w91\n") && x.text.contains("Show full reply (91 words)"), "the page draws the button by the word count")
        #expect(faded(x).contains("w91"), "and the fade over the foot")
        #expect(!shown(reply(words(90))).text.contains("Show full"))
    }

    @Test func theFadeIsAtTheFootOfWhatShowsAndYourMessageHasNone() {
        let paragraphs = (1...30).map { "paragraph \($0) of this reply" }.joined(separator: "\n\n")
        let x = shown(reply(paragraphs))
        // The last 2.5 em hold more than one of these one-line paragraphs, and never the first.
        #expect(faded(x).split(separator: "\n").count >= 2 && !faded(x).contains("paragraph 1 "))
        let mine = shown(Turn(uid: "u", message: words(600, "m")))
        #expect(mine.text.contains("Show all (600 words)") && !mine.text.contains("m600") && faded(mine).isEmpty)
    }

    @Test func aReplyThatIsOneCodeBoxIsCutAndCopyStillGivesAllOfIt() {
        let code = (1...100).map { "line number \($0)" }.joined(separator: "\n")
        let x = shown(reply("```sh\n" + code + "\n```"))
        // 302 words: the two fence lines of the markdown count too, as the page counts a reply.
        #expect(x.text.contains("line number 1\u{2028}") && !x.text.contains("line number 100") && x.text.contains("Show full reply (302 words)") && valid(x))
        #expect(x.links.contains(code), "the whole code travels with the cut box")
    }

    @Test func aReplyThatIsOneTableKeepsItsFirstRowsAndTheRestAreHiddenWords() throws {
        let table = "| a | b |\n|---|---|\n" + (1...60).map { "| cell\($0)x | cell\($0)y |" }.joined(separator: "\n")
        let t = reply(table)
        let x = shown(t)
        let rows = try #require(drawnTable(x)).rows.count
        #expect(rows >= 2 && rows < 61 && x.text.contains("Show full reply ("))
        let hidden = try #require(FoldText.segments(turn: t, open: []).first)
        #expect(hidden.text.contains("cell60y") && !hidden.text.contains("cell1x") && hidden.pieces.first?.table == true && (hidden.pieces.first?.skip ?? 0) > 0)
    }

    @Test func aCutTableCountsItsRowsAsTallAsTheyAreDrawnAcrossTheColumn() throws {
        // The second cell takes two lines in a column as wide as its words alone give it, and one when the table fills the 600 points.
        let row = "| k | one two three four five six seven eight nine ten eleven |"
        let kept = try #require(drawnTable(shown(reply("| a | b |\n|---|---|\n" + Array(repeating: row, count: 30).joined(separator: "\n"))))).rows.count
        // 13.5 em of 16 points is 216: the header and five rows of one line, about 30 each, fit; rows of two lines would stop after three.
        #expect(kept >= 5)
    }

    @Test func aCutTableHasTheColumnsItHasWhenOpened() throws {
        let t = reply("| a | b |\n|---|---|\n" + String(repeating: "| k | v |\n", count: 60) + "| k | a much longer cell in the last row, far past the height |")
        let folded = try #require(drawnTable(shown(t)))
        let open = try #require(drawnTable(TurnTextMaker.make(t, open: ["reply"]).clipped(width: 600)))
        #expect(folded.rows.count < open.rows.count && folded.layout.widths == open.layout.widths)
    }

    // MARK: One layout for each folded text (the cost of a cut is its text layout)

    /// The pass that built every form of a turn's folds: how many folded texts it cut and how many text layouts that took.
    func built(_ t: Turn, open: Set<String> = []) -> ClipPass {
        // Its own memory, so that no other test's texts are in it.
        let pass = ClipPass(memory: ClipMemory())
        _ = FoldText.details(turn: t, open: open, pass: pass)
        return pass
    }
    func layouts(_ t: Turn, open: Set<String> = []) -> Int { built(t, open: open).layouts }

    @Test func aRepliesClosedAndOpenedFormsAreCutAndLaidOutOnce() {
        // The closed form is cut at the height; the opened one is built whole and has nothing to cut.
        let closed = built(reply(words(300)))
        #expect(closed.cuts == 1 && closed.layouts == 1 && closed.hits == 0)
        let opened = built(reply(words(300)), open: ["reply"])
        #expect(opened.cuts == 0 && opened.layouts == 0, "open, there is no fold and nothing to cut")
    }

    @Test func aReplyAndALongMessageAreCutAndLaidOutOnceEach() {
        let both = built(Turn(uid: "m", message: words(300, "m"), reply: words(300)))
        #expect(both.cuts == 2 && both.layouts == 2)
    }

    @Test func aLongMessageAmongTheEarlierOnesIsLaidOutOnceForAllItsForms() {
        // The oldest two messages are the "earlier" ones and the first is long: it is in the earlier messages' opened form and in its own
        // closed form, which are two builds of one folded text.
        let notes = [words(400, "old"), "Second message."] + (3...10).map { "Message \($0) on the way." }
        let steps = (0..<10).map { TurnStep(kind: "ran", summary: "cmd \($0)", notesBefore: $0 + 1) }
        let pass = built(Turn(uid: "e", notes: notes, steps: steps))
        #expect(pass.layouts == 1 && pass.cuts == pass.layouts + pass.hits, "every cut is a layout or a lookup")
        #expect(pass.hits >= 1, "the long message's other forms were found in the memory, not cut again")
    }

    @Test func aTextThePassHasLaidOutIsCutTheSameWithNoOtherLayout() {
        let code = (1...40).map { "echo line \($0)" }.joined(separator: "\n")
        let made = TurnTextMaker.make(reply(words(120) + "\n\n- one\n- two\n\n```sh\n" + code + "\n```\n\n" + words(120, "z")))
        let pass = ClipPass(memory: ClipMemory())
        let first = made.clipped(width: 500, pass: pass), again = made.clipped(width: 500, pass: pass)
        #expect(pass.layouts == 1 && pass.cuts == 2 && pass.hits == 1, "the second cut of the same text and column asks the layout nothing new")
        #expect(again.text == first.text && again.runs == first.runs && again.links == first.links)
        let alone = made.clipped(width: 500, pass: ClipPass(memory: nil))
        #expect(alone.text == first.text && alone.runs == first.runs && alone.links == first.links, "what a pass remembers never changes a cut")
        _ = made.clipped(width: 300, pass: pass)
        #expect(pass.layouts == 2, "another column is another layout")
    }

    @Test func theFindBarsCutOfATurnFindsTheLayoutsTheDisplayMade() {
        // The display cuts the turn when it assembles it; the find bar then builds each fold's forms again, in the same column. Each folded
        // text of the second is the same text as the first's (a reply, your message, an agent's message), so nothing is laid out again.
        let t = Turn(uid: "f", message: words(300, "m"), reply: words(300), notes: [words(300, "n")], steps: [TurnStep(kind: "ran", summary: "cmd", notesBefore: 1)])
        let memory = ClipMemory()
        let display = ClipPass(memory: memory)
        _ = TurnTextMaker.make(t).clipped(width: 480, pass: display)
        #expect(display.layouts == 3)
        let find = ClipPass(memory: memory)
        let segments = FoldText.segments(turn: t, open: [], width: 480, pass: find)
        #expect(segments.contains { $0.keys == ["reply"] } && segments.contains { $0.keys == ["message"] } && segments.contains { $0.keys.last?.hasPrefix("note:") == true })
        #expect(find.layouts == 0 && find.hits == find.cuts && find.cuts >= 3, "every folded text of the turn was in the memory")
        #expect(memory.lookups.answered >= 3 && memory.lookups.answered <= memory.lookups.asked)
    }

    /// A reply that is only a table of `rows` rows: long enough to be cut.
    func tableReply(_ rows: Int = 60, cell: String = "k") -> Turn { reply("| a | b |\n|---|---|\n" + (1...rows).map { "| \(cell)\($0) | v |" }.joined(separator: "\n")) }

    @Test func aTextWithATableIsLaidOutAndItsTableMeasuredOnce() throws {
        let made = TurnTextMaker.make(tableReply())
        let pass = ClipPass(memory: ClipMemory())
        let first = made.clipped(width: 600, pass: pass), again = made.clipped(width: 600, pass: pass)
        #expect(pass.layouts == 1 && pass.tableMeasures == 1, "the second cut of the same table in the same column asks nothing new")
        #expect(again.text == first.text && again.runs == first.runs && again.links == first.links)
        // The cut is what a cut with no memory at all gives: the same rows, as wide and as tall.
        let alone = made.clipped(width: 600, pass: ClipPass(memory: nil))
        #expect(alone.text == first.text && alone.runs == first.runs && alone.links == first.links)
        let kept = try #require(drawnTable(first)), fresh = try #require(drawnTable(alone))
        #expect(kept.rows.count == fresh.rows.count && kept.layout.widths == fresh.layout.widths && kept.layout.heights == fresh.layout.heights)
        _ = made.clipped(width: 300, pass: pass)
        #expect(pass.layouts == 2 && pass.tableMeasures == 2, "another column draws the table another width")
    }

    @Test func theSameTableInTwoTextsIsMeasuredOnce() {
        let pass = ClipPass(memory: ClipMemory())
        let table = "| a | b |\n|---|---|\n" + (1...60).map { "| k\($0) | v |" }.joined(separator: "\n")
        _ = TurnTextMaker.make(reply("First words.\n\n" + table)).clipped(width: 600, pass: pass)
        _ = TurnTextMaker.make(reply("Other words entirely.\n\n" + table)).clipped(width: 600, pass: pass)
        #expect(pass.layouts == 2 && pass.tableMeasures == 1, "two texts, one table")
        _ = TurnTextMaker.make(tableReply(60, cell: "other")).clipped(width: 600, pass: pass)
        #expect(pass.tableMeasures == 2, "a table with other words is another table")
    }

    @Test func theFindBarsCutOfATableFindsWhatTheDisplayMeasured() {
        let t = tableReply()
        let memory = ClipMemory()
        let display = ClipPass(memory: memory)
        _ = TurnTextMaker.make(t).clipped(width: 480, pass: display)
        #expect(display.layouts == 1 && display.tableMeasures == 1)
        let find = ClipPass(memory: memory)
        #expect(FoldText.segments(turn: t, open: [], width: 480, pass: find).contains { $0.keys == ["reply"] })
        #expect(find.layouts == 0 && find.tableMeasures == 0, "the table's layout and its size were in the memory")
    }

    @Test func textsThatDifferInStyleAreAnotherLayoutAndSameWordsAreNot() {
        // The words are the same: one of them is bold in the second, so a run has another style.
        let plain = reply(words(300)), bold = reply("**w1** " + (2...300).map { "w\($0)" }.joined(separator: " "))
        let pass = ClipPass(memory: ClipMemory())
        let a = TurnTextMaker.make(plain), b = TurnTextMaker.make(bold)
        #expect(a.text == b.text && a.runs != b.runs)
        _ = a.clipped(width: 500, pass: pass); _ = b.clipped(width: 500, pass: pass)
        #expect(pass.layouts == 2, "the same words in another style are another layout")
        _ = TurnTextMaker.make(reply(words(300))).clipped(width: 500, pass: pass)
        #expect(pass.layouts == 2 && pass.hits == 1, "the same words in the same style, made again, are the first layout")
    }

    @Test func aFullMemoryLetsTheOldestGoAndKeepsWhatWasUsedLast() {
        // Each text costs a few kilobytes; this memory holds about three of them in each of its two generations.
        let memory = ClipMemory(limit: 40_000)
        let turns = (1...30).map { reply(words(300, "t\($0)w")) }
        for t in turns { _ = TurnTextMaker.make(t).clipped(width: 500, pass: ClipPass(memory: memory)) }
        #expect(memory.count > 0 && memory.count < 30, "the memory is bounded")
        let last = ClipPass(memory: memory), first = ClipPass(memory: memory)
        _ = TurnTextMaker.make(turns[29]).clipped(width: 500, pass: last)
        _ = TurnTextMaker.make(turns[0]).clipped(width: 500, pass: first)
        #expect(last.hits == 1 && last.layouts == 0, "the text cut last is still there")
        #expect(first.hits == 0 && first.layouts == 1, "the first is gone")
        memory.clear()
        #expect(memory.count == 0)
    }

    @Test func whatTheMemoryRemembersNeverChangesACut() {
        let code = (1...40).map { "echo line \($0)" }.joined(separator: "\n")
        let turns: [Turn] = [
            reply(words(300)),
            Turn(uid: "m", message: words(300, "m")),
            Turn(uid: "n", notes: [words(300, "n"), "Second."], steps: [TurnStep(kind: "ran", summary: "cmd", notesBefore: 1)]),
            reply(words(120) + "\n\n- one\n- two\n\n> quoted words\n\n```sh\n" + code + "\n```\n\n" + words(120, "z")),
            tableReply(), tableReply(40, cell: "x"),
            reply("| a | b | c |\n|---|---|---|\n" + (1...50).map { "| k\($0) | v | a longer cell with more words in it |" }.joined(separator: "\n")),
        ]
        func same(_ x: TurnText, _ y: TurnText) -> Bool {
            let tx = x.runs.filter { $0.table >= 0 }.map { x.tables[Int($0.table)] }, ty = y.runs.filter { $0.table >= 0 }.map { y.tables[Int($0.table)] }
            return x.text == y.text && x.runs == y.runs && x.links == y.links && tx.count == ty.count
                && zip(tx, ty).allSatisfy { $0.rows.count == $1.rows.count && $0.layout.widths == $1.layout.widths && $0.layout.heights == $1.layout.heights }
        }
        // One memory for all of it, asked in two orders and from several threads at once.
        let memory = ClipMemory()
        var wrong = 0
        for order in [turns, Array(turns.reversed())] {
            for width in [300, 480, 600] as [CGFloat] {
                for t in order {
                    let made = TurnTextMaker.make(t)
                    if !same(made.clipped(width: width, pass: ClipPass(memory: memory)), made.clipped(width: width, pass: ClipPass(memory: nil))) { wrong += 1 }
                }
            }
        }
        #expect(wrong == 0)
        let made = turns.map { TurnTextMaker.make($0) }
        let lock = NSLock()
        var threadsWrong = 0
        DispatchQueue.concurrentPerform(iterations: 24) { i in
            let m = made[i % made.count], width: CGFloat = [300, 480, 600][i % 3]
            let ok = same(m.clipped(width: width, pass: ClipPass(memory: memory)), m.clipped(width: width, pass: ClipPass(memory: nil)))
            if !ok { lock.lock(); threadsWrong += 1; lock.unlock() }
        }
        #expect(threadsWrong == 0)
    }

    @Test func aTablesSizeIsKeptByItsWordsAndItsColumns() {
        // The same words in three columns and in two are two tables, and another width is another size.
        let pass = ClipPass(memory: ClipMemory())
        func cut(_ t: String, width: CGFloat = 600) { _ = TurnTextMaker.make(reply(t)).clipped(width: width, pass: pass) }
        let rows = (1...60).map { "| k\($0) | v |" }.joined(separator: "\n")
        cut("| a | b |\n|---|---|\n" + rows)
        cut("| a | b | c |\n|---|---|---|\n" + (1...60).map { "| k\($0) | v | |" }.joined(separator: "\n"))
        #expect(pass.tableMeasures == 2)
        cut("| a | b |\n|---|---|\n" + rows)
        #expect(pass.tableMeasures == 2 && pass.hits == 1)
        cut("| a | b |\n|---|---|\n" + rows, width: 320)
        #expect(pass.tableMeasures == 3)
    }

    @Test func twoTextsThatAreEqualToAStringButNotTheSameUnitsAreTwoLayouts() {
        // U+212B (the angstrom sign) and U+00C5 are one letter to a Swift String and two inputs to a layout.
        let a = TurnTextMaker.make(reply("\u{212B} " + words(300))), b = TurnTextMaker.make(reply("\u{00C5} " + words(300)))
        #expect(a.text == b.text && Array(a.text.utf16) != Array(b.text.utf16))
        let pass = ClipPass(memory: ClipMemory())
        _ = a.clipped(width: 500, pass: pass); _ = b.clipped(width: 500, pass: pass)
        #expect(pass.layouts == 2 && pass.hits == 0, "the exact code units decide, not what a String calls equal")
        _ = a.clipped(width: 500, pass: pass)
        #expect(pass.layouts == 2 && pass.hits == 1)
    }

    @Test func aTablesWordsAreMadeOnlyWhenASizeIsWorkedOut() {
        let table = TableModel(header: [[Inline(text: "a")], [Inline(text: "b")]], rows: (1...5).map { [[Inline(text: "k\($0)")], [Inline(text: "v")]] })
        #expect(table.cellsMade == 0)
        _ = table.stretched(to: 600)
        let first = table.cellsMade
        #expect(first == 12, "6 rows of 2 cells, once each for the natural widths and both heights")
        _ = table.stretched(to: 600); _ = table.stretched(to: 600); _ = table.layout; _ = table.stretched(to: 0)
        #expect(table.cellsMade == first, "an answer already worked out makes no words (the views ask for it all the time)")
        _ = table.stretched(to: 900)
        #expect(table.cellsMade == first + 12, "another width is measured again, with its words made once")
    }

    @Test func wordsAreCountedByWhitespace() {
        #expect(Clip.words("") == 0 && Clip.words("  a  b\nc\t") == 3)
    }
}
