import Testing
import Foundation
@testable import ConnReader

/// Slice F1: the mirror with two kinds of substitution, a table's words in place of its attachment character and the words a closed fold hides
/// put in before a storage character. The reference is the mirror written out as a string the slow way.
@Suite("Native reader: the mirror with hidden text") @MainActor struct FoldMirrorTests {
    func assembled(_ replies: [String]) -> Assembled {
        Assembler.assemble(replies.enumerated().map { TurnTextMaker.make(Turn(uid: "t\($0.offset)", reply: $0.element)) })
    }

    func hidden(_ text: String, at offset: Int, uid: String = "t0", pieces: [FoldSegment.Piece]? = nil) -> Mirror.Hidden {
        let seg = FoldSegment(anchorKey: "reply", anchor: .partEnd, keys: ["reply"], before: 0, closedLength: 0, openLength: 0, text: text,
                              pieces: pieces ?? [.init(virtual: 0, open: 0, length: text.utf16.count, table: false)])
        return Mirror.Hidden(offset: offset, uid: uid, segment: seg)
    }

    /// The mirror as a string: each storage character in turn, a hidden text before the character it is inserted at, a table's words in place of
    /// its attachment. `at[s]` is where storage character `s` starts in it.
    func reference(_ a: Assembled) -> (text: String, at: [Int]) {
        let s = a.text.string as NSString
        var out = "", at: [Int] = []
        var hiddenAt = a.mirror.hidden.makeIterator()
        var nextHidden = hiddenAt.next()
        for i in 0..<s.length {
            while let h = nextHidden, h.offset <= i { out += h.text as String; nextHidden = hiddenAt.next() }
            at.append(out.utf16.count)
            if let t = a.mirror.tableIndex(atStorage: i) { out += a.mirror.tables[t].mirror.text } else { out += s.substring(with: NSRange(location: i, length: 1)) }
        }
        while let h = nextHidden { out += h.text as String; nextHidden = hiddenAt.next() }
        return (out, at)
    }

    func setUp(_ a: Assembled) {
        let s = a.text.string as NSString
        // A hidden text after the first line of each turn, one at the very start, and one at the end of the text.
        var items: [Mirror.Hidden] = [hidden("HEAD hidden words", at: 0)]
        for (i, start) in a.starts.enumerated() {
            let line = s.paragraphRange(for: NSRange(location: start, length: 0))
            items.append(hidden("turn\(i) hidden needle words", at: NSMaxRange(line), uid: "t\(i)"))
            if i == 1 { items.append(hidden("second at the same place", at: NSMaxRange(line), uid: "t\(i)")) }
        }
        items.append(hidden("TAIL hidden", at: s.length, uid: "t9"))
        a.mirror.setHidden(items)
    }

    let replies = ["one needle", "| a | b |\n|---|---|\n| 1 | needle |", "two", "| c |\n|---|\n| 3 |\n\nafter needle", "three"]

    @Test func everyOffsetMapsBothWaysWithTablesAndHiddenTextsMixed() {
        let a = assembled(replies)
        setUp(a)
        let ref = reference(a)
        let m = a.mirror
        let s = a.text.string as NSString
        #expect(m.length == ref.text.utf16.count && m.hiddenTextCount == 8)
        for o in 0..<s.length {
            #expect(m.mirrorOffset(o) == ref.at[o], "storage \(o)")
            if let t = m.tableIndex(atStorage: o) { if case .table(let i, let off) = m.place(ref.at[o]) { #expect(i == t && off == 0) } else { Issue.record("table char \(o) is not in its table") } }
            else if case .text(let back) = m.place(ref.at[o]) { #expect(back == o, "back to \(o)") } else { Issue.record("storage \(o) is not text") }
        }
        // Every mirror offset is in the text, a table or a hidden text, and the hidden ones read back the words.
        let hs = [0]
        _ = hs
        var seen = 0
        for p in 0..<m.length {
            switch m.place(p) {
            case .fold(let k, let off):
                seen += 1
                let words = m.hidden[k].text
                #expect(words.character(at: off) == (ref.text as NSString).character(at: p), "hidden \(k) at \(off)")
            case .table(let i, let off): #expect((m.tables[i].mirror.text as NSString).character(at: off) == (ref.text as NSString).character(at: p))
            case .text(let s0): #expect(s.character(at: s0) == (ref.text as NSString).character(at: p))
            }
        }
        #expect(seen == (0..<m.hiddenTextCount).reduce(0) { $0 + m.hidden[$1].text.length })
    }

    @Test func theFinderSeesTilingPiecesThatAreTheReferenceString() {
        let a = assembled(replies)
        setUp(a)
        let ref = reference(a).text as NSString
        let storage = a.text.string as NSString
        var at = 0, pieces = 0, folds = 0, tables = 0
        while at < a.mirror.length {
            let seg = a.mirror.segment(at: at, storage: storage)
            #expect(seg.range.location == at && seg.range.length > 0, "a piece starts where the last one ended, at \(at)")
            #expect(seg.text == ref.substring(with: seg.range), "piece at \(at)")
            if seg.isFold { folds += 1 }
            if seg.isTable { tables += 1 }
            at = NSMaxRange(seg.range); pieces += 1
        }
        #expect(at == a.mirror.length && folds == 8 && tables == 2 && pieces > 9)
    }

    @Test func findSeesTextTablesAndHiddenTextInOrderAndNeverAcrossAnInsertionPoint() {
        let a = assembled(replies)
        setUp(a)
        let ref = reference(a).text as NSString
        let storage = a.text.string as NSString
        for q in ["needle", "NEEDLE", "hidden", "one", "e", "turn1 hidden needle", "second at"] {
            let hits = a.mirror.search(q, in: storage)
            #expect(hits.map(\.location) == hits.map(\.location).sorted(), "\(q) in order")
            for h in hits { #expect(ref.substring(with: h).compare(q, options: [.caseInsensitive]) == .orderedSame, "\(q) at \(h.location)") }
            // Every match of the reference string is found, except one that runs across a hidden text's end or a table's end.
            var expected = 0, from = 0
            while from < ref.length {
                let r = ref.range(of: q, options: .caseInsensitive, range: NSRange(location: from, length: ref.length - from))
                if r.location == NSNotFound { break }
                var ok = true
                if case .fold(let k, let off) = a.mirror.place(r.location) { ok = off + r.length <= a.mirror.hidden[k].text.length }
                else if case .table(let i, let off) = a.mirror.place(r.location) { ok = off + r.length <= a.mirror.tables[i].mirror.length }
                else if case .text = a.mirror.place(r.location), case .text = a.mirror.place(r.location + r.length - 1) {} else { ok = false }
                if ok { expected += 1 }
                from = r.location + 1
            }
            #expect(hits.count == expected, "\(q): \(hits.count) found, \(expected) in the reference")
        }
        // "needle" is in the text twice, in a table once, and in the hidden texts once for each turn.
        #expect(a.mirror.search("needle", in: storage).count == 3 + 5)
        // A hidden text sits inside a word of the storage: "on" + hidden + "e" is not a match for "one", and the hidden words are not text.
        let b = assembled(["abcdef"])
        let at = (b.text.string as NSString).range(of: "abcdef").location
        b.mirror.setHidden([hidden("XYZ", at: at + 3)])
        let bs = b.text.string as NSString
        #expect(b.mirror.search("abcdef", in: bs).isEmpty && b.mirror.search("abc", in: bs).count == 1 && b.mirror.search("def", in: bs) == [NSRange(location: at + 6, length: 3)])
    }

    @Test func aMatchInHiddenTextIsInOnePieceOfItOnly() {
        let a = assembled(["body"])
        // Two runs of the opened text with a label between them that was left out: a match across them is not one.
        let pieces: [FoldSegment.Piece] = [.init(virtual: 0, open: 0, length: 5, table: false), .init(virtual: 5, open: 20, length: 5, table: false)]
        a.mirror.setHidden([hidden("firstsecon", at: 2, pieces: pieces)])
        #expect(a.mirror.search("stse", in: a.text.string as NSString).isEmpty)
        #expect(a.mirror.search("first", in: a.text.string as NSString).count == 1 && a.mirror.search("secon", in: a.text.string as NSString).count == 1)
    }

    @Test func aRangeAcrossAHiddenTextMapsBackAndForth() {
        let a = assembled(["abcdef", "ghi"])
        let o = (a.text.string as NSString).range(of: "abcdef").location
        a.mirror.setHidden([hidden("XYZ", at: o + 3)])
        // Storage "cde" is in the mirror "cXYZde": the range spans the hidden text between c and d.
        #expect(a.mirror.mirrorRange(NSRange(location: o + 2, length: 3)) == NSRange(location: o + 2, length: 6))
        #expect(a.mirror.storageRange(NSRange(location: o + 2, length: 6)) == NSRange(location: o + 2, length: 3))
        // A range that is inside the hidden text is the point it is inserted at; it covers no character.
        #expect(a.mirror.storageRange(NSRange(location: o + 3, length: 2)) == NSRange(location: o + 3, length: 0))
        #expect(a.mirror.mirrorOffset(o + 3) == o + 6 && a.mirror.mirrorOffset(o + 2) == o + 2 && a.mirror.length == a.text.length + 3)
        if case .fold(let k, let off) = a.mirror.place(o + 4) { #expect(k == 0 && off == 1) } else { Issue.record("not in the hidden text") }
        // Copy is the storage's: hidden text is never copied.
        #expect(a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length)).contains("abcdef") && !a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length)).contains("XYZ"))
    }

    @Test func aTurnReplacedInPlaceMovesTheLaterHiddenTextsAndEqualsAFreshMirror() {
        let a = assembled(replies)
        setUp(a)
        // Turn 2 is replaced by a longer text with a table, the way the controller does it: its own hidden texts go first, then the range.
        let old = TurnTextMaker.make(Turn(uid: "t2", reply: replies[2]))
        let new = TurnTextMaker.make(Turn(uid: "t2", reply: "two grew\n\n| x |\n|---|\n| 9 |\n\nand more words"))
        let cache = AttributeCache()
        let piece = Assembler.piece(new, cache: cache)
        let start = a.starts[2], end = a.starts[3]
        #expect(end - start == old.length)
        let before = a.mirror.hidden.map { ($0.uid, $0.offset) }
        a.mirror.removeHidden(uids: ["t2"])
        a.text.replaceCharacters(in: NSRange(location: start, length: end - start), with: piece.text)
        a.mirror.replace(range: NSRange(location: start, length: end - start), newLength: piece.text.length, with: piece.tables.map { (start + $0.offset, $0.table, $0.attachment) })
        let delta = piece.text.length - (end - start)
        #expect(delta > 0)
        let after = a.mirror.hidden.map { ($0.uid, $0.offset) }
        let expected = before.filter { $0.0 != "t2" }.map { ($0.0, $0.1 >= end ? $0.1 + delta : $0.1) }
        #expect(after.map(\.0) == expected.map(\.0) && after.map(\.1) == expected.map(\.1))
        // A fresh mirror of the same turns and the same hidden texts agrees with it everywhere.
        let fresh = Assembler.assemble([replies[0], replies[1], "two grew\n\n| x |\n|---|\n| 9 |\n\nand more words", replies[3], replies[4]].enumerated().map { TurnTextMaker.make(Turn(uid: "t\($0.offset)", reply: $0.element)) })
        fresh.mirror.setHidden(a.mirror.hidden)
        #expect(a.text.string == fresh.text.string && a.mirror.offsets == fresh.mirror.offsets && a.mirror.starts == fresh.mirror.starts)
        #expect(a.mirror.length == fresh.mirror.length && reference(a).text == reference(fresh).text)
        let ns = a.text.string as NSString
        #expect(a.mirror.search("needle", in: ns) == fresh.mirror.search("needle", in: ns) && a.mirror.search("9", in: ns) == fresh.mirror.search("9", in: ns))
        #expect(reference(a).text.utf16.count == a.mirror.length)
    }

    @Test func aSnapshotIsAFrozenCopy() {
        let a = assembled(replies)
        setUp(a)
        let snap = a.mirror.snapshot()
        let hits = snap.search("needle", in: a.text.string as NSString)
        a.mirror.setHidden([])
        #expect(snap.search("needle", in: a.text.string as NSString) == hits && snap.hiddenTextCount == 8 && a.mirror.hiddenTextCount == 0)
        #expect(snap.length == reference(a).text.utf16.count + 7 * 0 + snap.hidden.reduce(0) { $0 + $1.text.length })
    }

    @Test func noHiddenTextIsTheMirrorAsBefore() {
        let a = assembled(replies)
        let plain = a.mirror.search("needle", in: a.text.string as NSString)
        let ref = reference(a)
        #expect(a.mirror.length == ref.text.utf16.count && a.mirror.hiddenTextCount == 0 && plain.count == 3)
        for o in 0..<a.text.length { #expect(a.mirror.mirrorOffset(o) == ref.at[o]) }
    }
}
