import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Slice F1: a copy never carries the reader's own labels (a fold's line, "Show less", a run's row, a code box's language and Copy line).
@Suite("Native reader: copy leaves the reader's labels out") @MainActor struct CopyLabelTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }

    /// Turns built with their open parts, assembled the way the reader shows them.
    func assembled(_ turns: [Turn], open: [String: Set<String>] = [:]) -> Assembled {
        Assembler.assemble(turns.map { TurnTextMaker.make($0, open: open[$0.uid] ?? []) })
    }

    func range(of word: String, in a: Assembled) -> NSRange { (a.text.string as NSString).range(of: word) }

    let longReply = (1...60).map { "alpha\($0)" }.joined(separator: " ") + "\n\n" + (1...60).map { "beta\($0)" }.joined(separator: " ") + "\n\nThe end."

    @Test func aCopyAcrossAFoldLineLeavesItsLabelOut() {
        let a = assembled([Turn(uid: "a", reply: longReply, verdict: "no-action"), Turn(uid: "b", reply: "Next turn.")])
        let whole = NSRange(location: 0, length: a.text.length)
        #expect(a.text.string.contains("Show full reply ("))
        let text = a.mirror.copyText(a.text, range: whole)
        #expect(!text.contains("Show full reply") && !text.contains("words)"))
        #expect(text.contains("alpha60\n") && text.contains("Next turn."))
        // The line's own newline goes with it. The label-blind copy (a bare string has no links to read) is the same text with the line in it.
        let plain = a.mirror.copyText(a.text.string as NSString, range: whole)
        let label = plain.components(separatedBy: "\n").first { $0.hasPrefix("Show full reply (") } ?? ""
        #expect(!label.isEmpty && plain.replacingOccurrences(of: label + "\n", with: "") == text)
    }

    @Test func aSelectionThatStartsInsideALabelDropsTheRestOfIt() {
        let a = assembled([Turn(uid: "a", reply: longReply, verdict: "no-action"), Turn(uid: "b", reply: "Next turn.")])
        let label = range(of: "Show full reply", in: a)
        let from = label.location + 5
        let text = a.mirror.copyText(a.text, range: NSRange(location: from, length: a.text.length - from))
        #expect(!text.contains("full reply") && !text.contains("words)") && text.contains("Next turn."))
    }

    @Test func aSelectionOfOnlyALabelCopiesNothing() {
        let a = assembled([Turn(uid: "a", reply: longReply, verdict: "no-action")])
        let line = (a.text.string as NSString).paragraphRange(for: range(of: "Show full reply", in: a))
        #expect(a.mirror.copyText(a.text, range: line) == "")
        #expect(a.mirror.copyText(a.text, range: range(of: "Show full reply", in: a)) == "")
        #expect(a.mirror.copyAttributed(a.text, range: line, tableAttributes: [:]).length == 0)
    }

    @Test func aCopyAcrossACodeBoxGivesItsLinesWithoutTheHeader() {
        let a = assembled([Turn(uid: "a", reply: "Before.\n\n```swift\nlet a = 1\nlet b = 2\n```\n\nAfter.")])
        #expect(a.text.string.contains("Copy\nlet a = 1"))
        let text = a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length))
        #expect(text.contains("Before.\nlet a = 1\nlet b = 2\n") && text.contains("After.") && !text.contains("Copy") && !text.contains("swift") && !text.contains("\u{2028}"))
        // A box with no language has the header "Copy" alone.
        let b = assembled([Turn(uid: "a", reply: "```\nplain\n```")])
        let t2 = b.mirror.copyText(b.text, range: NSRange(location: 0, length: b.text.length))
        #expect(t2.contains("plain") && !t2.contains("Copy"))
        // A selection that starts below the header is the code as it was.
        let line = range(of: "let b = 2", in: a)
        #expect(a.mirror.copyText(a.text, range: line) == "let b = 2")
    }

    @Test func showLessAndARunRowAreLabelsToo() {
        let turn = Turn(uid: "a", reply: longReply, steps: ["one", "two", "three"].map { TurnStep(kind: "ran", summary: $0) }, verdict: "no-action")
        let a = assembled([turn], open: ["a": ["reply", "run:0"]])
        let s = a.text.string
        #expect(s.contains("Show less") && s.contains("\u{25BC}\u{FE0E} 3 steps"))
        let text = a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length))
        #expect(!text.contains("Show less") && !text.contains("3 steps") && text.contains("alpha1 ") && text.contains("The end."))
        // A step's row is content, not a label: it is copied.
        #expect(text.contains("one") && text.contains("two") && text.contains("three"))
    }

    @Test func aTurnWithNoLabelCopiesByteForByteAsBefore() {
        let a = assembled([Turn(uid: "a", reply: "Intro\n\n| h1 | h2 |\n|---|---|\n| a | b |\n| c | d |\n\nOutro"), Turn(uid: "b", message: "Hello there", reply: "A [link](https://example.com/x) and `code`.")])
        let whole = NSRange(location: 0, length: a.text.length)
        let blind = a.mirror.copyText(a.text.string as NSString, range: whole)
        #expect(a.mirror.copyText(a.text, range: whole) == blind)
        #expect(blind.contains("Intro\nh1\th2\na\tb\nc\td\nOutro"))
        let at = a.mirror.offsets[0]
        #expect(a.mirror.copyText(a.text, range: NSRange(location: at, length: 1)) == "h1\th2\na\tb\nc\td")
        // Rich text too: the same words, with no label.
        let rich = a.mirror.copyAttributed(a.text, range: whole, tableAttributes: [:])
        #expect(rich.string == blind)
    }

    @Test func aCopyAcrossTwoTurnsWithLabelsInBoth() {
        let a = assembled([Turn(uid: "a", reply: longReply, verdict: "no-action"), Turn(uid: "b", reply: longReply, verdict: "no-action")])
        let text = a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length))
        #expect(!text.contains("Show full") && text.components(separatedBy: "alpha60").count == 3)
        let rich = a.mirror.copyAttributed(a.text, range: NSRange(location: 0, length: a.text.length), tableAttributes: [:])
        #expect(!rich.string.contains("Show full") && rich.string == text)
    }

    #if os(macOS)
    @Test func aLabelOnlySelectionLeavesThePasteboardAsItWas() {
        let c = ReaderController()
        c.install([TurnTextMaker.make(Turn(uid: "a", reply: longReply, verdict: "no-action"))])
        let pb = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.copy-label-test.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents(); pb.setString("kept", forType: .string)
        let ns = c.storage.string as NSString
        let label = ns.paragraphRange(for: ns.range(of: "Show full reply"))
        #expect(c.write(label, to: pb) == false)
        #expect(pb.string(forType: .string) == "kept")
        // A selection with words in it is written, without the label.
        #expect(c.write(NSRange(location: 0, length: c.storage.length), to: pb))
        let got = pb.string(forType: .string) ?? ""
        #expect(got.contains("alpha1 ") && !got.contains("Show full reply"))
    }
    #endif
}
