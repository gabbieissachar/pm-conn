import Testing
import Foundation
@testable import ConnReader

/// Slice F1: the words a closed fold hides are, by construction, the words that appear when it opens, and the segment says where they will sit.
@Suite("Native reader: the words a closed fold hides") struct FoldTextTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }

    func chrome() throws -> [Turn] {
        try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "chrome", "exchanges": FakeReaderData.chromeExchanges(id: "chrome")])).turns
    }

    func step(_ n: Int, notesBefore: Int = 0) -> TurnStep { TurnStep(kind: "ran", summary: "cmd \(n)", notesBefore: notesBefore) }

    /// Holds every segment of a turn against the turn's own text, closed and opened: the part is where the anchor says, in both forms, and
    /// each piece of the hidden words is the opened text there.
    @discardableResult
    func verify(_ t: Turn, open: Set<String> = [], sourceLocation: SourceLocation = #_sourceLocation) -> [FoldText.Detail] {
        func made(_ o: Set<String>) -> TurnText { TurnTextMaker.make(t, open: o).clipped(width: Clip.width) }
        let closed = made(open)
        let details = FoldText.details(turn: t, open: open)
        for d in details {
            let s = d.segment
            let label = "\(s.keys) in \(t.uid)"
            // A fold inside another (a message among the earlier ones) has its line only once the outer fold is open; the closed turn
            // has the outer fold's line, where the hidden text is put.
            var here = closed
            if FoldText.line(of: s.anchorKey, in: closed) == nil {
                #expect(s.keys.count > 1 && FoldText.line(of: s.keys[0], in: closed) != nil, "the outer fold's line of \(label)", sourceLocation: sourceLocation)
                here = made(open.union(s.keys.dropLast()))
            }
            guard let line = FoldText.line(of: s.anchorKey, in: here) else { Issue.record("no line for \(label)", sourceLocation: sourceLocation); continue }
            let ns = here.text as NSString
            let start = s.anchor == .partStart ? line.start : line.end - s.closedLength
            #expect(start >= 0 && start + s.closedLength <= ns.length && ns.substring(with: NSRange(location: start, length: s.closedLength)) == d.actual.text, "the closed part of \(label)", sourceLocation: sourceLocation)
            #expect(s.before >= 0 && s.before <= s.closedLength, "where \(label) belongs", sourceLocation: sourceLocation)
            let opened = made(open.union(s.keys))
            guard let l2 = FoldText.line(of: s.anchorKey, in: opened) else { Issue.record("no opened line for \(label)", sourceLocation: sourceLocation); continue }
            let ons = opened.text as NSString
            let start2 = s.anchor == .partStart ? l2.start : l2.end - s.openLength
            #expect(start2 >= 0 && start2 + s.openLength <= ons.length && ons.substring(with: NSRange(location: start2, length: s.openLength)) == d.target.text, "the open part of \(label)", sourceLocation: sourceLocation)
            // The pieces tile the hidden words and each is the opened text at its place (a table: its words in place of its attachment).
            let vs = s.text as NSString
            var next = 0
            for p in s.pieces {
                #expect(p.virtual == next, "pieces tile the words of \(label)", sourceLocation: sourceLocation)
                next = p.virtual + p.length
                if p.table {
                    #expect(ons.character(at: start2 + p.open) == 0xFFFC, "a table piece of \(label) is an attachment", sourceLocation: sourceLocation)
                } else {
                    let there = ons.substring(with: NSRange(location: start2 + p.open, length: p.length)).replacingOccurrences(of: "\u{FFFC}", with: " ")
                    #expect(vs.substring(with: NSRange(location: p.virtual, length: p.length)) == there, "a text piece of \(label)", sourceLocation: sourceLocation)
                }
            }
            #expect(next == vs.length, "pieces cover the words of \(label)", sourceLocation: sourceLocation)
            // No label of the reader's own is in the words, whatever the labels say.
            #expect(!s.text.contains("\u{FFFC}"), "no attachment character in \(label)", sourceLocation: sourceLocation)
        }
        return details
    }

    @Test func aLongReplyHidesItsLaterBlocksAndTheirTableAsWords() throws {
        let t = try chrome()[0]
        let d = verify(t)
        #expect(d.count == 1)
        let s = d[0].segment
        #expect(s.keys == ["reply"] && s.anchorKey == "reply" && s.anchor == .partEnd)
        #expect(s.text.contains("beta60") && s.text.contains("items.reduce(0, +)") && s.text.contains("The end of the long reply."))
        #expect(s.text.contains(FakeReaderData.tableWord) && s.text.contains("apples\t3\t\(FakeReaderData.tableWord)"), "the table is its words, a tab between cells")
        #expect(!s.text.contains("alpha1 ") && !s.text.contains("Show full") && !s.text.contains("Show less"), "what is shown, and the labels, are not hidden text")
        #expect(s.pieces.contains { $0.table })
        // The text belongs right after what the closed part shows: its last words come before it.
        let closed = d[0].actual.text as NSString
        #expect(closed.substring(to: s.before).contains("alpha60\n"))
    }

    @Test func aShortReplyOrAnOpenFoldHidesNothing() throws {
        let all = try chrome()
        #expect(FoldText.segments(turn: all[2], open: []).isEmpty && FoldText.segments(turn: all[3], open: []).isEmpty)
        #expect(FoldText.segments(turn: all[0], open: ["reply"]).isEmpty, "an open fold hides nothing")
        #expect(FoldText.segments(turn: Turn(uid: "x", reply: "short"), open: []).isEmpty)
        verify(all[0], open: ["reply"])
    }

    /// Slice C4: a reply that asks you something still open folds like any other, so find reaches the words behind its fold too. The box over
    /// the fold is not part of the part, which the anchor (the fold's own line at the end of the reply) finds with the box above it.
    @Test func aReplyThatAsksYouSomethingHidesItsLaterWordsLikeAnyOther() throws {
        let t = try chrome()[1]
        #expect(t.needsYou)
        let d = verify(t)
        #expect(d.count == 1 && d[0].segment.keys == ["reply"] && d[0].segment.anchor == .partEnd)
        #expect(FoldText.segments(turn: t, open: ["reply"]).isEmpty, "open, it hides nothing")
        verify(t, open: ["reply"])
    }

    @Test func aRunOfStepsAndALongMessageEachHideTheirText() throws {
        let t = try chrome()[9]
        let d = verify(t)
        let keys = d.map(\.segment.keys)
        #expect(keys.contains(["run:0"]) && keys.contains(["run:7"]) && keys.contains(["note:1"]))
        let run0 = try #require(d.first { $0.segment.keys == ["run:0"] }).segment
        #expect(run0.anchor == .partStart && run0.text.contains("grep -rn") && run0.text.contains("Ran") && !run0.text.contains("\u{25B6}") && !run0.text.contains("\u{25BC}"))
        // The step's row text is kept (it is content), the row of the run is not.
        #expect(!run0.text.contains("7 steps"))
        let note = try #require(d.first { $0.segment.keys == ["note:1"] }).segment
        #expect(note.anchor == .partEnd && note.text.contains("note300") && !note.text.contains("note1 "))
        // With the run open, only the rest of the turn's folds remain.
        let after = verify(t, open: ["run:0"]).map(\.segment.keys)
        #expect(!after.contains(["run:0"]) && after.contains(["run:7"]))
    }

    @Test func aClosedRunsWordsKeepAStepApartFromItsCountsAndItsFailure() {
        let t = Turn(uid: "g", steps: [TurnStep(kind: "edited", summary: "one.swift", added: 3, removed: 1), TurnStep(kind: "ran", summary: "npm test", failed: true)])
        let d = verify(t)
        #expect(d.count == 1 && d[0].segment.text.contains("one.swift +3 \u{2212}1") && d[0].segment.text.contains("npm test failed"))
    }

    @Test func aRunPastTenStepsHidesItsRestBehindTwoKeys() {
        let t = Turn(uid: "r", steps: (0..<14).map { step($0) })
        let d = verify(t)
        #expect(d.map(\.segment.keys) == [["run:0"], ["run:0", "run:0:all"]])
        #expect(d[0].segment.text.contains("cmd 0") && d[0].segment.text.contains("cmd 9") && !d[0].segment.text.contains("cmd 10"))
        #expect(d[1].segment.text.contains("cmd 10") && d[1].segment.text.contains("cmd 13") && !d[1].segment.text.contains("cmd 9"))
        // Both sit at the end of the closed row's line, the second after the first.
        #expect(d[0].segment.before == d[0].segment.closedLength && d[1].segment.before == d[1].segment.closedLength)
        // With the run open, the rest is behind its own line and its text is where that line is.
        let open = verify(t, open: ["run:0"])
        #expect(open.map(\.segment.keys) == [["run:0:all"]])
        #expect(open[0].segment.text.contains("cmd 10") && open[0].segment.text.contains("cmd 13") && !open[0].segment.text.contains("cmd 9"))
        #expect(open[0].segment.before < open[0].segment.closedLength, "inside the part, before the line that says how many more")
        verify(t, open: ["run:0", "run:0:all"])
        #expect(FoldText.segments(turn: t, open: ["run:0", "run:0:all"]).isEmpty)
    }

    @Test func theEarlierMessagesHideTheirTextAndTheLongOnesAmongThemTheirOwn() {
        // Ten messages with a call after each; the oldest two are the "earlier" ones, and the first of them is long.
        let notes = [words(400, "old"), "Second message."] + (3...10).map { "Message \($0) on the way." }
        let t = Turn(uid: "e", notes: notes, steps: (0..<10).map { step($0, notesBefore: $0 + 1) })
        let d = verify(t)
        let keys = d.map(\.segment.keys)
        #expect(keys.contains(["earlier"]) && keys.contains(["earlier", "note:0"]), "a message inside the earlier ones has its own segment")
        let earlier = d.first { $0.segment.keys == ["earlier"] }!.segment
        #expect(earlier.anchor == .partStart && earlier.text.contains("Second message.") && earlier.text.contains("old1 ") && !earlier.text.contains("Hide earlier") && !earlier.text.contains("old400"), "the shown part of the long message is in the earlier text, its rest is not")
        let inner = d.first { $0.segment.keys == ["earlier", "note:0"] }!.segment
        #expect(inner.text.contains("old400") && !inner.text.contains("old1 "))
        // With the earlier messages open, only the long message among them has a message fold (each of their runs of one step has its row).
        func noteKeys(_ open: Set<String>) -> [[String]] { verify(t, open: open).map(\.segment.keys).filter { $0.last!.hasPrefix("note:") } }
        #expect(noteKeys(["earlier"]) == [["note:0"]] && noteKeys(["earlier", "note:0"]).isEmpty)
        // A long message open already is shown in full in the earlier text, so it has no segment of its own.
        let e2 = verify(t, open: ["note:0"])
        #expect(e2.first { $0.segment.keys == ["earlier"] }?.segment.text.contains("old400") == true && noteKeys(["note:0"]) == [])
    }

    @Test func aParagraphCutInTheMiddleHidesTheRestOfItsWordsFromTheCut() throws {
        let t = Turn(uid: "c", reply: words(400, "long"))
        let d = verify(t)
        #expect(d.count == 1)
        let s = d[0].segment
        // The hidden words begin with the one after the last that shows.
        let last = try #require((d[0].actual.text as NSString).substring(to: s.before).split(whereSeparator: \.isWhitespace).last)
        let n = try #require(Int(last.dropFirst(4)))
        #expect(s.text.split(whereSeparator: \.isWhitespace).first.map(String.init) == "long\(n + 1)" && s.text.contains("long400"))
    }

    @Test func aLabelsWordsInHiddenTextAreKeptAndOnlyTheReadersOwnLinesAreLeftOut() {
        let t = Turn(uid: "l", reply: words(400, "intro") + "\n\nPress Show less or Copy or Show full reply (3 words) to see.\n\n```sh\necho Show less\n```")
        let d = verify(t)
        #expect(d.count == 1 && d[0].segment.text.contains("Press Show less or Copy or Show full reply (3 words) to see.") && d[0].segment.text.contains("echo Show less"))
        // The box's own Copy line is part of the opened text, as the storage has it, so find sees what the storage will have.
        #expect(d[0].segment.text.contains("Copy\necho Show less"))
    }

    @Test func aSurrogatePairAtTheCutIsNeverSplit() {
        // The emoji are one long run across the clip's height, so the cut falls among their surrogate pairs.
        let t = Turn(uid: "s", reply: words(90, "a") + " " + String(repeating: "😀", count: 1500) + " " + words(40, "b"))
        #expect(TurnTextMaker.make(t).clipped(width: Clip.width).text.contains("😀"), "some of the run shows")
        let parts = verify(t)
        #expect(parts.contains { $0.segment.text.contains("😀") }, "and some of it is hidden")
        for d in parts { #expect(d.segment.text.utf16.count == (d.segment.text as NSString).length && !d.segment.text.unicodeScalars.contains("\u{FFFD}")) }
    }

    @Test func everyChromeTurnPassesTheOracleClosedAndWithEachFoldOpened() throws {
        for t in try chrome() {
            verify(t)
            for d in FoldText.details(turn: t, open: []) { verify(t, open: Set(d.segment.keys)) }
        }
    }
}
