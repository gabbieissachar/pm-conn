import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Slice Q3's groups in the built text: a turn's message is one bubble and its reply one card, every paragraph of a group carries the group's mark and indents, and the
/// buttons are in the page's order with the page's words.
@Suite("Native reader cards: the builder") struct CardBuilderTests {
    static let uid = "abcdef12-3456-4789-8abc-def012345678"
    static let tags: Set<UInt8> = [CardKind.you, .mate, .peer, .reply, .replyNeeds].reduce(into: []) { $0.insert($1.rawValue) }

    func turn(source: String = "captain", who: String = "You", message: String = "Can you check this?\n\nThen tell me.", reply: String = "The answer.\n\n- one\n- two\n\n```swift\nlet x = 1\n```\n\nAfter.",
              extra: (inout [String: Any]) -> Void = { _ in }) -> Turn {
        var o: [String: Any] = ["uid": Self.uid, "input": message, "label": who, "source": source, "at": 1_797_000_000.0, "reply": reply, "reply_at": 1_797_000_100.0, "verdict": "no-action"]
        extra(&o)
        return try! LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
    }

    /// Each run with its text and style.
    func runs(_ t: TurnText) -> [(text: String, style: StyleKey)] {
        let u = Array(t.text.utf16)
        var at = 0
        return t.runs.map { r in defer { at += Int(r.length) }; return (String(decoding: u[at..<(at + Int(r.length))], as: UTF16.self), t.styles[Int(r.style)]) }
    }
    func kinds(_ t: TurnText) -> [CardKind] { runs(t).map { CardCode.kind($0.style.card) } }

    @Test func aTurnIsABubbleAndACardForEachSource() {
        for (source, bubble) in [("captain", CardKind.you), ("firstmate", .mate), ("peer", .peer), ("continued", .peer), ("", .you), ("something-new", .you)] {
            let t = TurnTextMaker.make(turn(source: source))
            let k = kinds(t)
            #expect(k.first == bubble && k.last == .reply && Set(k) == [bubble, .reply], "\(source): \(k)")
        }
        // A wake-up has no bubble: its line is plain and the card follows.
        let wake = TurnTextMaker.make(turn(source: "wake", who: "Wake-up"))
        #expect(kinds(wake).first == CardKind.none && kinds(wake).last == .reply && !kinds(wake).contains(.you))
        // A reply that asks you something still open has the yellow edge, and only that card.
        let asks = TurnTextMaker.make(turn { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" })
        #expect(kinds(asks).last == .replyNeeds && !kinds(asks).contains(.reply))
        let settled = TurnTextMaker.make(turn { $0["verdict"] = "needs-you"; $0["ask_state"] = "settled" })
        #expect(kinds(settled).last == .reply)
    }

    @Test func aTurnWithNoReplyAndNoStepsHasNoCard() {
        let bare = TurnTextMaker.make(turn(reply: ""))
        #expect(Set(kinds(bare)) == [.you] && !bare.text.contains("Reply"), "\(kinds(bare)) \(runs(bare).map(\.text))")
        let steps = TurnTextMaker.make(turn(reply: "") { $0["steps"] = [["k": "ran", "s": "ls", "o": 1]] })
        #expect(kinds(steps).last == .reply, "the agent's steps alone are a card")
        let notes = TurnTextMaker.make(turn(reply: "") { $0["narration"] = ["A message on the way."] })
        #expect(kinds(notes).last == .reply)
    }

    @Test func eachGroupStartsOnceAndItsLastParagraphKeepsTheBottomPadding() {
        let t = TurnTextMaker.make(turn())
        let r = runs(t)
        let starts = r.filter { CardCode.starts($0.style.card) }
        #expect(starts.map { CardCode.kind($0.style.card) } == [.you, .reply], "one start for the bubble and one for the card")
        for kind in [CardKind.you, .reply] {
            let m = CardLook.metrics(kind)
            let group = r.filter { CardCode.kind($0.style.card) == kind }
            #expect(Double(group.first!.style.para.before) == Double(m.firstBefore), "the first paragraph holds the margin, the border and the padding above")
            #expect(Double(group.last!.style.para.after) == Double(m.lastAfter), "the last paragraph holds the border and the padding below")
        }
    }

    @Test func everyParagraphOfAGroupHasTheGroupsIndentsAndNoRunSpansAParagraphStart() {
        let t = TurnTextMaker.make(turn { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" })
        for run in runs(t) {
            let kind = CardCode.kind(run.style.card)
            guard kind != .none else { continue }
            let m = CardLook.metrics(kind)
            // The group's left edge is in every paragraph's indent (a list item and a code box add their own on top), and a paragraph's tail keeps its right edge.
            #expect(run.style.para.indent >= Float(m.indent), "\(run.text.debugDescription) in \(kind)")
            #expect(run.style.para.measure > 0 || run.style.para.tail >= Float(m.tail), "\(run.text.debugDescription)")
            let breaks = run.text.filter { $0 == "\n" }.count
            #expect(breaks == 0 || (breaks == 1 && run.text.hasSuffix("\n")), "a run ends with its paragraph: \(run.text.debugDescription)")
        }
    }

    @Test func aMessageWithABlankLineKeepsItsParagraphsTight() {
        let t = TurnTextMaker.make(turn())
        let message = runs(t).filter { $0.text.contains("check") || $0.text.contains("Then tell") }
        #expect(message.count == 2 && message.allSatisfy { CardCode.kind($0.style.card) == .you })
        // Paragraph spacing inside a bubble is none (the page's `pre-wrap` has line breaks, not margins) except the bubble's own bottom padding.
        #expect(message[0].style.para.after == 0)
    }

    @Test func theNameAndTheNotesOfTheMessageLineAreThePages() {
        func head(_ t: Turn) -> String { TurnTextMaker.make(t).text.spaced.components(separatedBy: "\n")[0] }
        #expect(head(turn()).hasPrefix("You  "))
        #expect(head(turn(who: "/clear all") { $0["kind"] = "command" }).hasPrefix("You ran /clear  "), "a command reads You ran and its first word")
        #expect(head(turn(source: "firstmate", who: "Firstmate")).hasPrefix("Firstmate  ") && head(turn(source: "peer", who: "fm-reviewer")).hasPrefix("fm-reviewer  "))
        #expect(head(turn { $0["absorbed"] = true }).contains("\u{00B7} sent while it was busy") && !head(turn()).contains("busy"))
    }

    @Test func theButtonsAreInThePagesOrderWithThePagesWordsForEachState() {
        func lines(_ open: Set<String> = []) -> [String] { TurnTextMaker.make(turn(), open: open).text.spaced.components(separatedBy: "\n") }
        func reply(_ open: Set<String> = []) -> String { lines(open).first { $0.contains(" Queue ") || $0.contains(" Done ") } ?? "" }
        #expect(lines()[0].hasSuffix(" Pin Hide") && reply().hasSuffix(" Queue Pin Hide Reply"), "\(lines())")
        #expect(lines(["pinned:in", "pinned:reply"])[0].hasSuffix(" Pinned Hide") && reply(["pinned:reply"]).hasSuffix(" Queue Pinned Hide Reply"))
        #expect(lines(["hiddenshown:in"])[0].hasSuffix(" Pin Show again") && reply(["hiddenshown:reply"]).hasSuffix(" Queue Pin Show again Reply"))
        #expect(reply(["queued:reply"]).hasSuffix(" Done Pin Hide Reply"))
        // The look each state draws: a pressed pill, the filled Done, Reply in the blue, the rest at rest.
        func looks(_ open: Set<String>) -> [PillKind] { runs(TurnTextMaker.make(turn(), open: open)).compactMap { PillKind(rawValue: $0.style.pill) }.filter { $0 != .none } }
        #expect(looks([]) == [.plain, .plain, .plain, .plain, .plain, .reply])
        #expect(looks(["pinned:in", "queued:reply", "hiddenshown:reply"]) == [.pressed, .plain, .filled, .plain, .pressed, .reply])
    }

    @Test func aQueuedReplyIsMarkedForTheBlueEdge() {
        let t = TurnTextMaker.make(turn(), open: ["queued:reply"])
        #expect(runs(t).filter { CardCode.kind($0.style.card) == .reply }.allSatisfy { CardCode.isQueued($0.style.card) })
        #expect(!runs(t).filter { CardCode.kind($0.style.card) == .you }.contains { CardCode.isQueued($0.style.card) })
    }

    @Test func aGroupSurvivesTheBuildCache() throws {
        let t = TurnTextMaker.make(turn { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" })
        let back = try #require(BuildCache.decode(BuildCache.encode([t]))[t.uid])
        #expect(back.styles == t.styles && back.runs == t.runs && back.text == t.text)
        #expect(back.styles.contains { $0.card != 0 } && back.styles.contains { $0.pill != 0 })
        #expect(BuildCache.valid(back))
    }
    @Test func aQuoteAndAListItemAreCappedFromTheCardsEdgeNotFromTheirOwnIndent() {
        let t = TurnTextMaker.make(turn(reply: "Intro.\n\n> A quote.\n\n- an item\n  - a nested item"))
        let m = CardLook.metrics(.reply)
        for run in runs(t) where run.style.para.measure > 0 && CardCode.kind(run.style.card) == .reply {
            #expect(run.style.para.capFrom == Float(m.indent), "\(run.text.debugDescription)")
        }
        let quote = runs(t).first { $0.text.hasPrefix("A quote") }
        #expect(quote.map { $0.style.para.indent > Float(m.indent) } == true, "the quote is indented further than the card's own edge")
        // Outside a group nothing is added.
        #expect(TurnTextMaker.p(measure: 560).capFrom == 0)
    }

    @Test func aQueuedReplyHasItsPlaceInTheQueueBeforeTheTime() {
        func header(_ open: Set<String>) -> String { TurnTextMaker.make(turn(), open: open).text.spaced.components(separatedBy: "\n").first { $0.hasSuffix(" Reply") } ?? "" }
        #expect(header(["queued:reply", "queuepos:2of5"]).contains("Queued \u{00B7} 2 of 5 Mon") || header(["queued:reply", "queuepos:2of5"]).contains("Queued \u{00B7} 2 of 5 "), "\(header(["queued:reply", "queuepos:2of5"]))")
        #expect(!header(["queued:reply"]).contains("Queued") && !header([]).contains("Queued"), "no place, no chip")
        #expect(!header(["queuepos:x"]).contains("Queued") && !header(["queuepos:3of"]).contains("Queued"), "a key that is not a place is left out")
        let chip = runs(TurnTextMaker.make(turn(), open: ["queued:reply", "queuepos:2of5"])).first { $0.text.contains("Queued") }
        #expect(chip?.style.tag == .typed, "the page's queue chip is the blue one")
    }

    @Test func aNoBreakSpaceInYourOwnWordsIsCopiedAsItIsAndOnlyTheButtonGapsCollapse() {
        let message = "keep\u{00A0}this and\u{2003}this"
        let a = Assembler.assemble([TurnTextMaker.make(turn(message: message))])
        let copied = a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length))
        #expect(copied.contains("keep\u{00A0}this"), "a no-break space in the message stays")
        #expect(copied.contains("Pin Hide") && !copied.contains("\u{2002}") && !copied.contains("\u{2009}"), "the maker's own gaps are one space")
        // A button label with two words keeps its ordinary space, so Find and Copy read it as written.
        let again = TurnTextMaker.make(turn(), open: ["hiddenshown:in"]).text
        #expect(again.contains("Show again") && !again.contains("Show\u{00A0}again"))
    }

    #if os(macOS)
    @MainActor @Test func aCodeBoxInsideACardStopsAtTheCardsWords() {
        let t = TurnTextMaker.make(turn(reply: "Look:\n\n```swift\nlet x = 1\n```\n\nAfter."))
        let a = Assembler.assemble([t])
        let delegate = ReaderLayoutDelegate()
        let content = NSTextContentStorage(); content.textStorage = a.text
        let layout = NSTextLayoutManager(); layout.delegate = delegate
        content.addTextLayoutManager(layout); content.primaryTextLayoutManager = layout
        let tc = NSTextContainer(size: CGSize(width: 456, height: 0)); tc.lineFragmentPadding = PageTokens.linePadding; layout.textContainer = tc
        layout.ensureLayout(for: layout.documentRange)
        var boxes: [ReaderBoxFragment] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { f in if let b = f as? ReaderBoxFragment { boxes.append(b) }; return true }
        let m = CardLook.metrics(.reply)
        // Two fragments are one box: the line with Copy and the code under it (parity slice Q8).
        #expect(boxes.count == 2 && boxes.filter(\.isHead).count == 1 && boxes.allSatisfy { $0.insetLeft == m.textLeft && $0.insetRight == m.textRight }, "boxes=\(boxes.count) \(boxes.map { [$0.insetLeft, $0.insetRight] })")
        #expect(boxes.allSatisfy { $0.renderingSurfaceBounds.width <= 456 + 1 })
    }
    #endif
}
