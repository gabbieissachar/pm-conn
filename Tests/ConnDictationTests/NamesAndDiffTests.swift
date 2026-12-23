// The names list the recognizer is given, and the word diff the cleanup card shows.
import Testing
import Foundation
@testable import ConnDictation

@Suite("Dictation names: the contextual strings") struct DictationNamesTests {
    @Test func tiersComeInTheReportsOrder() {
        let out = DictationNames.rank(selected: "leader-demo", registered: ["big-boss", "firstmate"], agents: ["checkout-flow-fix", "cart-empty-state"], sessions: ["demo"], projects: ["conn", "base"])
        #expect(out == ["leader-demo", "big-boss", "firstmate", "checkout-flow-fix", "cart-empty-state", "demo", "conn", "base"])
    }

    @Test func aNameThatDiffersOnlyInCaseIsADuplicateAndTheFirstSpellingWins() {
        let out = DictationNames.rank(selected: "Herdr", registered: ["herdr", "HERDR", "Archon"], agents: ["archon"])
        #expect(out == ["Herdr", "Archon"])
    }

    @Test func nothingBeyondTheLimitGoesIn() {
        let many = (0..<150).map { "name-\($0)" }
        let out = DictationNames.rank(selected: "first", registered: many)
        #expect(out.count == 100)
        #expect(out.first == "first")
        #expect(out.last == "name-98")
        #expect(DictationNames.rank(registered: many, limit: 5).count == 5)
    }

    @Test func emptyLongAndMultiLineEntriesAreDropped() {
        let out = DictationNames.rank(selected: "  ", registered: ["", "  spaced  ", String(repeating: "a", count: 65), "two\nlines", String(repeating: "b", count: 64)])
        #expect(out == ["spaced", String(repeating: "b", count: 64)])
    }

    @Test func noSourcesGiveAnEmptyList() {
        #expect(DictationNames.rank().isEmpty)
    }
}

@Suite("Text diff: words kept, removed and added") struct TextDiffTests {
    private func rebuild(_ segments: [DiffSegment], _ ops: Set<DiffOp>) -> [String] {
        segments.filter { ops.contains($0.op) }.flatMap { TextDiff.words($0.text) }
    }

    @Test func identicalTextIsOneKeep() {
        #expect(TextDiff.segments(from: "send it now", to: "send it now") == [DiffSegment(.keep, "send it now")])
    }

    @Test func aReplacedWordShowsRemovedThenAdded() {
        let s = TextDiff.segments(from: "ask FM send to run", to: "ask fm-send to run")
        #expect(s == [DiffSegment(.keep, "ask"), DiffSegment(.remove, "FM send"), DiffSegment(.add, "fm-send"), DiffSegment(.keep, "to run")])
    }

    @Test func theSegmentsRebuildBothTexts() {
        let cases: [(String, String)] = [
            ("", ""), ("", "new words"), ("old words", ""), ("a b c d", "d c b a"), ("run dot slash run dot sh", "run ./run.sh"),
            ("xin chào các bạn", "xin chào bạn ơi"), ("same", "same same"), ("one two three", "one two three four"),
        ]
        for (old, new) in cases {
            let s = TextDiff.segments(from: old, to: new)
            #expect(rebuild(s, [.keep, .remove]) == TextDiff.words(old), "old \(old)")
            #expect(rebuild(s, [.keep, .add]) == TextDiff.words(new), "new \(new)")
        }
    }

    @Test func punctuationIsPartOfTheWord() {
        let s = TextDiff.segments(from: "run it, now", to: "run it now")
        #expect(s.contains(DiffSegment(.remove, "it,")) && s.contains(DiffSegment(.add, "it")))
    }

    @Test func hunksNameTheReplacedRuns() {
        let h = TextDiff.hunks(old: ["ask", "FM", "send", "to", "run"], new: ["ask", "fm-send", "to", "run", "now"])
        #expect(h == [TextDiff.Hunk(old: 1..<3, new: 1..<2), TextDiff.Hunk(old: 5..<5, new: 4..<5)])
    }

    @Test func aHugeTextIsOneReplaceInsteadOfAHugeTable() {
        let a = (0..<2500).map { "a\($0)" }.joined(separator: " "), b = (0..<2500).map { "b\($0)" }.joined(separator: " ")
        let s = TextDiff.segments(from: a, to: b)
        #expect(s.map(\.op) == [.remove, .add])
    }
}
