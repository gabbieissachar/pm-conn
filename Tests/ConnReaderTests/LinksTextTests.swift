import Testing
import Foundation
@testable import ConnReader

/// What slice C5's text maker does with a reply's words: a key an earlier reply asked is a link to that reply, and the words that may name another
/// session are marked for the view to read. Built text only (no view).
@Suite("Native reader: key links and the words that may name a session") struct LinksTextTests {
    func runs(_ t: TurnText) -> [(text: String, link: String?, style: StyleKey)] {
        let ns = t.text as NSString
        var at = 0
        return t.runs.map { r in
            defer { at += Int(r.length) }
            return (ns.substring(with: NSRange(location: at, length: Int(r.length))), r.link >= 0 ? t.links[Int(r.link)] : nil, t.styles[Int(r.style)])
        }
    }
    func turn(_ reply: String, keys: [String: String] = ["E1": "t-ask", "E3": "t-ask3"], _ f: (inout [String: Any]) -> Void = { _ in }) -> Turn {
        var o: [String: Any] = ["uid": "u1", "label": "You", "input": "hi", "reply": reply, "key_links": keys]
        f(&o)
        return try! LiveConversation.decode(try! JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
    }
    func keyLinked(_ t: TurnText) -> [String] { runs(t).filter { $0.link?.hasPrefix("conn-reader:turn?a=key") == true }.map(\.text) }
    func link(_ uid: String) -> String { ReaderAction.turn("key", uid).link }

    // MARK: Key links

    @Test func aKeyInProseIsALinkToTheReplyThatAskedIt() {
        let t = TurnTextMaker.make(turn("Your answers to E1-E3 are open. Answer as E1=a; and **E3** too."))
        #expect(keyLinked(t) == ["E1", "E3", "E1", "E3"])
        let first = runs(t).first { $0.link != nil && $0.text == "E1" }
        #expect(first?.link == link("t-ask") && first?.style.color == .accent)
        #expect(runs(t).first { $0.text == "E3" }?.link == link("t-ask3"))
        // The words around a key keep their style and are marked as a reply's words.
        #expect(runs(t).contains { $0.text.hasPrefix("Your answers to ") && $0.link == nil && $0.style.refs })
    }

    @Test func aKeyInACodeSpanAnAbsentKeyAndAWordThatOnlyLooksLikeOneAreNotLinks() {
        let t = TurnTextMaker.make(turn("Run `E1` then E2 and G9 and HR2 and E10 and xE1."))
        #expect(keyLinked(t).isEmpty)
        #expect(t.text.contains("E1"))
    }

    @Test func aKeyInACodeBlockIsNotALinkAndNeitherIsOneInAnAgentsMessage() {
        let t = TurnTextMaker.make(turn("Before.\n\n```\nE1 in a box\n```\n\nAfter.", { $0["narration"] = ["E1 in a message on the way."]; $0["steps"] = [["k": "ran", "s": "echo E1", "o": 1]] }))
        #expect(keyLinked(t).isEmpty)
        #expect(!runs(t).contains { $0.style.refs && $0.text.contains("message on the way") })
    }

    @Test func aKeyInsideAFilePathIsPartOfThePathAndAKeyBesideItIsStillALink() {
        let t = TurnTextMaker.make(turn("See /tmp/E1.md and E1 again."))
        #expect(runs(t).filter { $0.link == ReaderAction.file("/tmp/E1.md").link }.map(\.text) == ["/tmp/E1.md"])
        #expect(keyLinked(t) == ["E1"])
    }

    @Test func aKeyIsLinkedInAHeadingAListAndAQuoteAsOnThePage() {
        let t = TurnTextMaker.make(turn("## About E1\n\n- first E3\n\n> quoted E1"))
        #expect(keyLinked(t) == ["E1", "E3", "E1"])
    }

    @Test func aLinkIsOnlyMadeForAnIdAClickCanReadBackAndNeverToTheTurnItself() {
        let t = TurnTextMaker.make(turn("E1 and E3 and F2", keys: ["E1": "has space", "E3": "u1", "F2": "ok-id"]))
        #expect(keyLinked(t) == ["F2"])
        #expect(runs(t).first { $0.text == "F2" }?.link == link("ok-id"))
    }

    @Test func aTurnWithNoKeyLinksIsBuiltWithNoKeyLink() {
        #expect(keyLinked(TurnTextMaker.make(turn("E1 is open", keys: [:]))).isEmpty)
        #expect(TurnTextMaker.keyLinks(of: turn("E1", keys: [:])).isEmpty)
    }

    // MARK: Tooltips (the words are the page's: `refLink` and `linkKeyRefs` in template.html)

    #if os(macOS)
    func tip(_ built: Assembled, _ word: String) -> String? {
        let r = (built.text.string as NSString).range(of: word)
        return r.location == NSNotFound ? nil : built.text.attribute(.toolTip, at: r.location, effectiveRange: nil) as? String
    }

    @Test func aKeyLinksTooltipNamesTheKeyAndAWebLinkHasNoneOfTheReadersWords() {
        let built = Assembler.assemble([TurnTextMaker.make(turn("Answer E3 or see [the page](https://example.com/x)."))])
        #expect(tip(built, "E3") == "Open the reply that asked E3")
        #expect(tip(built, "the page") == nil && tip(built, "Answer") == nil)
    }

    @Test func aSessionLinksTooltipNamesItsTabOrTheStartOfItsIdAndFollowsARename() {
        let other = "88888888-aaaa-bbbb-cccc-000000000001", bare = "99999999-aaaa-bbbb-cccc-000000000002"
        func index(_ label: String) -> SessionRefs.Index {
            SessionRefs.index([LiveIndex.Entry(id: other, ids: [other], object: "a", stamp: "1", pane: label),
                               LiveIndex.Entry(id: bare, ids: [bare], object: "b", stamp: "1")])
        }
        let built = Assembler.assemble([TurnTextMaker.make(turn("Ask leader-demo, \(other) or \(bare)."))], sessions: index("leader-demo"))
        #expect(tip(built, "leader-demo") == "Open leader-demo in the reader")
        #expect(tip(built, bare) == "Open 99999999 in the reader")
        // The tab is renamed: the link by id is the same conversation under its new name.
        #expect(tip(built, other) == "Open leader-demo in the reader")
        var memo: [String: Bool] = [:]
        #expect(SessionLinks.affected([other], old: index("leader-demo"), new: index("leader-mobile"), memo: &memo))
    }
    #endif

    // MARK: The words that may name a session

    @Test func onlyAReplysPlainWordsAndCodeSpansAreMarkedAndNothingThatIsAlreadyALink() {
        let t = TurnTextMaker.make(turn("Ask `big-boss` or leader-demo. See /tmp/a.md and https://example.com and [a link](https://example.com/x). **bold-words** E1.\n\n```\nleader-demo\n```", { $0["input"] = "from leader-demo"; $0["narration"] = ["note big-boss"]; $0["steps"] = [["k": "ran", "s": "echo big-boss", "o": 1]] }))
        let marked = runs(t).filter { $0.style.refs }
        #expect(marked.contains { $0.text == "big-boss" && $0.style.codeBack }, "an inline code span")
        #expect(marked.contains { $0.text.contains("leader-demo") && !$0.style.codeBack }, "plain words")
        #expect(marked.contains { $0.text == "bold-words" }, "bold words are the reply's words too")
        #expect(marked.allSatisfy { $0.link == nil && !$0.style.box && $0.style.tag == .none }, "no link, no code box, no label")
        #expect(!marked.contains { $0.text.contains("from leader-demo") || $0.text.contains("note big-boss") || $0.text.contains("echo") || $0.text == "You  " })
        #expect(runs(t).filter { $0.style.box }.allSatisfy { !$0.style.refs }, "a code block is never marked")
    }

    @Test func theFlagIsOnlyInTheReplysOwnTurnAndNotInAnOpenedOrFoldedOne() {
        let long = (1...120).map { "w\($0)" }.joined(separator: " ") + " tail-words"
        let folded = TurnTextMaker.make(turn(long))
        #expect(runs(folded).contains { $0.style.refs })
        let open = TurnTextMaker.make(turn(long), open: ["reply"])
        #expect(runs(open).contains { $0.style.refs && $0.text.contains("tail-words") })
    }

    @Test func theFlagSurvivesTheBuildCacheAndLeavesTheOtherStyleBitsAlone() {
        let t = TurnTextMaker.make(turn("Ask `big-boss` or leader-demo about E1. ~~gone-words~~ ```\nx\n```"))
        let back = BuildCache.decode(BuildCache.encode([t]))["u1"]
        #expect(back?.styles == t.styles && back?.runs == t.runs && back?.links == t.links && back?.text == t.text)
        #expect(t.styles.contains { $0.refs } && t.styles.contains { !$0.refs })
    }

    @Test func theCachedBytesDoNotDependOnAnyIndexOfConversations() {
        let a = BuildCache.encode([TurnTextMaker.make(turn("Ask leader-demo and big-boss."))])
        let b = BuildCache.encode([TurnTextMaker.make(turn("Ask leader-demo and big-boss."))])
        #expect(a == b && !String(decoding: a, as: UTF8.self).contains("session"), "no link of the session kind is in a built turn")
    }
}

/// What this slice knowingly does differently from the page (code review, low): keys are linked when the turn is built and sessions when the text is
/// put in the view, so the page's order (sessions first, a key inside a session link left alone) cannot hold for a label that holds a key.
@Suite("Native reader: key links and a label that holds a key") struct KeyInsideALabelTests {
    @Test func aKeyInsideAPaneLabelIsLinkedAsAKeyAndTheLabelAroundItIsNotLinkedAsASession() throws {
        let o: [String: Any] = ["uid": "u1", "label": "You", "input": "hi", "reply": "ask leader-E1 now", "key_links": ["E1": "t-ask"]]
        let t = try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
        let built = TurnTextMaker.make(t)
        let pieces = built.runs.map { r in r.link >= 0 ? built.links[Int(r.link)] : "" }
        #expect(pieces.contains(ReaderAction.turn("key", "t-ask").link), "the E1 is a key link, as the build decided")
        let label = SessionRefs.index([LiveIndex.Entry(id: "11111111-1111-4111-8111-111111111111", object: "s.json", stamp: "1", pane: "leader-E1")])
        let storage = Assembler.assemble([built], sessions: label).text
        var sessionLinks = 0
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, _, _ in if (v as? URL)?.absoluteString.contains("a=session") == true { sessionLinks += 1 } }
        #expect(sessionLinks == 0, "the page would link the whole label; here the key link splits it, a rare difference the README and the plan name")
    }
}
