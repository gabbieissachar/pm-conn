import Testing
import Foundation
@testable import ConnReader

/// Slice C3's marks in the built text: the buttons and their labels, a hidden part left out or drawn muted, and a marked turn never kept in the cache.
@Suite("Native reader marks: the text") struct MarkTextTests {
    static let uid = "abcdef12-3456-4789-8abc-def012345678"
    static func turn(message: String = "Please look at the plan", reply: String = "Here is the answer.\n\nSecond paragraph.", extra: (inout [String: Any]) -> Void = { _ in }) -> Turn {
        var o: [String: Any] = ["uid": uid, "input": message, "label": "You", "at": 1_797_000_000.0, "reply": reply, "reply_at": 1_797_000_100.0, "verdict": "no-action"]
        extra(&o)
        return try! LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
    }
    /// The built text's lines, with a label's no-break spaces read as spaces ("Show again").
    func lines(_ t: TurnText) -> [String] { t.text.spaced.components(separatedBy: "\n") }
    func runs(_ t: TurnText) -> [(text: String, style: StyleKey, link: String?)] {
        var out: [(String, StyleKey, String?)] = []
        var at = 0
        let u = Array(t.text.utf16)
        for r in t.runs {
            let n = Int(r.length)
            out.append((String(decoding: u[at..<(at + n)], as: UTF16.self).spaced, t.styles[Int(r.style)], r.link >= 0 ? t.links[Int(r.link)] : nil))
            at += n
        }
        return out
    }

    // MARK: Buttons

    @Test func anUnmarkedTurnHasPinHideInTheMessageLineAndQueuePinHideReplyInTheReplyLine() {
        let t = TurnTextMaker.make(Self.turn())
        let l = lines(t)
        #expect(l[0].hasSuffix(" Pin Hide"), "\(l[0])")
        // The reply line in the page's order (slice Q3): Queue, Pin, Hide, Reply, with no "Reply" word before the time.
        #expect(l[2].hasSuffix(" Queue Pin Hide Reply") && !l[2].hasPrefix("Reply"), "\(l[2])")
        #expect(t.links == ["conn-reader:turn?a=pin&v=in", "conn-reader:turn?a=hide&v=in", "conn-reader:turn?a=queue&v=reply", "conn-reader:turn?a=pin&v=reply", "conn-reader:turn?a=hide&v=reply",
                            "conn-reader:turn?a=reply"])
        // Every link reads back as the turn action it names.
        for l in t.links { #expect(URL(string: l).flatMap(ReaderAction.init) != nil, "\(l)") }
        #expect(!t.opened, "an unmarked turn is the cached form")
    }

    @Test func theLabelsFollowTheMarks() {
        let t = TurnTextMaker.make(Self.turn(), open: ["pinned:in", "pinned:reply", "queued:reply"])
        let l = lines(t)
        #expect(l[0].hasSuffix(" Pinned Hide") && l[2].hasSuffix(" Done Pinned Hide Reply"), "\(l[0]) / \(l[2])")
        #expect(t.opened, "a marked turn is never taken from or kept in the cache")
    }

    @Test func aTurnWithNoMessageOrNoReplyHasOnlyTheButtonsItCanUse() {
        let noReply = TurnTextMaker.make(Self.turn(reply: "") { $0["reply_at"] = nil })
        #expect(lines(noReply)[0].hasSuffix(" Pin Hide") && !noReply.text.contains("Queue") && !noReply.text.contains("Reply"))
        let noMessage = TurnTextMaker.make(Self.turn(message: ""))
        #expect(!lines(noMessage)[0].contains("Pin") && noMessage.text.contains("Queue"))
        let bareID = TurnTextMaker.make(Turn(uid: "t1", message: "m", reply: "r", replyAt: 1_797_000_100))
        #expect(!bareID.text.contains("Pin") && !bareID.text.contains("Queue"), "an id the stores would refuse carries no button")
    }

    // MARK: A hidden part

    @Test func aHiddenMessageIsLeftOutWithItsBubbleAndTheReplyCardStays() {
        let t = TurnTextMaker.make(Self.turn(), open: ["hidden:in"])
        #expect(!t.text.contains("Please look at the plan") && t.text.contains("Here is the answer."))
        // The page draws no hidden message: no bubble, no name, none of its buttons; the card's own line comes first.
        #expect(!t.text.contains("You  ") && !t.text.contains("Show again") && lines(t)[0].hasSuffix(" Queue Pin Hide Reply"), "\(lines(t)[0])")
        #expect(t.styles.allSatisfy { CardCode.kind($0.card) == .reply })
    }

    @Test func aHiddenReplyIsLeftOutWithItsLineItsFoldAndItsSteps() {
        let long = (1...200).map { "word\($0)" }.joined(separator: " ")
        let t = TurnTextMaker.make(Self.turn(reply: long) { $0["narration"] = ["A message on the way."]; $0["steps"] = [["k": "ran", "s": "ls", "o": 1]] }, open: ["hidden:reply"])
        #expect(t.text.contains("Please look at the plan") && !t.text.contains("word1") && !t.text.contains("Reply") && !t.text.contains("Show full") && !t.text.contains("on the way") && !t.text.contains("ran"))
        #expect(lines(t)[0].hasSuffix(" Pin Hide"), "the message keeps its buttons")
        #expect(t.links.allSatisfy { !$0.contains("reply") && !$0.contains("toggle") })
    }

    @Test func aHiddenOpenAskIsNotDrawnEitherAndTakesItsCardAndItsTagWithIt() {
        let t = TurnTextMaker.make(Self.turn { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" }, open: ["hidden:reply"])
        #expect(!t.text.contains("Here is the answer.") && !t.text.contains("Needs you"), "the page draws no hidden reply, an ask included: its tags are on the card")
        #expect(t.styles.allSatisfy { CardCode.kind($0.card) == .you })
    }

    @Test func aTurnWithEveryPartHiddenIsOneThinLine() {
        let t = TurnTextMaker.make(Self.turn(), open: ["hidden:in", "hidden:reply", "pinned:in"])
        #expect(t.text == "\n" && t.links.isEmpty && t.tables.isEmpty && t.opened && t.uid == Self.uid && t.hash == Self.turn().hash)
        #expect(t.styles.first?.font.size == 1)
        // A turn that has no reply counts as hidden once its message is.
        let bare = Self.turn(reply: "")
        #expect(TurnTextMaker.make(bare, open: ["hidden:in"]).text == "\n")
        #expect(TurnTextMaker.make(Self.turn(message: ""), open: ["hidden:reply"]).text == "\n")
        // Not while a part is still drawn.
        #expect(TurnTextMaker.make(Self.turn(), open: ["hidden:in", "hiddenshown:reply"]).text.contains("Here is the answer."))
    }

    @Test func theHiddenOnShowAreDrawnMutedWithTheirOwnShowAgain() {
        let t = TurnTextMaker.make(Self.turn(), open: ["hiddenshown:in", "hiddenshown:reply"])
        #expect(lines(t)[0].hasSuffix(" Pin Show again") && lines(t)[2].hasSuffix(" Queue Pin Show again Reply"), "\(lines(t)[0]) / \(lines(t)[2])")
        let body = runs(t).filter { $0.text.contains("Please look") || $0.text.contains("Here is the answer") }
        #expect(body.count == 2 && body.allSatisfy { $0.style.color == .secondary }, "the words are muted")
        let plain = TurnTextMaker.make(Self.turn())
        #expect(runs(plain).filter { $0.text.contains("Please look") }.allSatisfy { $0.style.color == .label })
        // The buttons stay buttons: still links, still the accent colour.
        #expect(runs(t).filter { $0.link != nil && $0.text == "Show again" }.count == 2 && runs(t).filter { $0.text == "Show again" }.allSatisfy { $0.style.color == .accent })
        // One part muted does not mute the other.
        let one = TurnTextMaker.make(Self.turn(), open: ["hiddenshown:in"])
        #expect(runs(one).filter { $0.text.contains("Here is the answer") }.allSatisfy { $0.style.color == .label })
        #expect(runs(one).filter { $0.text.contains("Please look") }.allSatisfy { $0.style.color == .secondary })
    }

    // MARK: Folds and the cache

    @Test func aFoldOpenedAndAMarkTogetherBothHold() {
        let long = (1...200).map { "word\($0)" }.joined(separator: " ")
        let folded = TurnTextMaker.make(Self.turn(reply: long), open: ["pinned:reply"])
        #expect(folded.text.contains("Show full reply") && lines(folded)[2].contains("Pinned"))
        let opened = TurnTextMaker.make(Self.turn(reply: long), open: ["pinned:reply", "reply"])
        #expect(opened.text.contains("word200") && opened.text.contains("Show less") && lines(opened)[2].contains("Pinned"))
        // A reply hidden while its fold is open leaves the fold out with it.
        let gone = TurnTextMaker.make(Self.turn(reply: long), open: ["hidden:reply", "reply"])
        #expect(!gone.text.contains("word200") && !gone.text.contains("Show less"))
    }

    @Test func aMarkedTurnIsBuiltFreshAndNeverKeptInTheCache() throws {
        let turns = [Self.turn(), Self.turn { $0["uid"] = "abcdef12-0000-4000-8000-000000000001" }]
        let plain = TurnBuild.build(turns, cached: [:]).0
        #expect(plain.allSatisfy { !$0.opened })
        // Cached in its plain form, the first turn is built again once it has a mark, and the second is taken from the cache.
        let cached = Dictionary(uniqueKeysWithValues: plain.map { ($0.uid, $0) })
        let (built, stats) = TurnBuild.build(turns, cached: cached, open: [turns[0].uid: ["pinned:reply"]])
        #expect(stats.built == 1 && stats.cached == 1 && built[0].opened && !built[1].opened && built[0].text != plain[0].text)
        // The cache file holds the plain form only.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mark-cache-\(UUID().uuidString)")
        _ = BuildCache.save(built, dir: dir, id: "conv")
        let back = BuildCache.load(dir, id: "conv")
        #expect(back[turns[0].uid] == nil && back[turns[1].uid] != nil, "the marked variant was not written")
        // A hidden turn (one thin line) is not kept either.
        let hidden = TurnBuild.build(turns, cached: [:], open: [turns[0].uid: ["hidden:in", "hidden:reply"]]).0
        _ = BuildCache.save(hidden, dir: dir, id: "conv2")
        #expect(BuildCache.load(dir, id: "conv2")[turns[0].uid] == nil)
    }

    @Test func theTurnsHashIsTheSameWithOrWithoutAMark() {
        let t = Self.turn()
        for open: Set<String> in [[], ["pinned:in"], ["hidden:in", "hidden:reply"], ["hiddenshown:reply"], ["queued:reply"]] {
            #expect(TurnTextMaker.make(t, open: open).hash == t.hash, "\(open)")
        }
    }

    @Test func theTextOfAnUnmarkedTurnIsTheSameAsBeforeButForItsButtons() {
        let with = TurnTextMaker.make(Self.turn())
        let without = TurnTextMaker.make(Self.turn(), buttons: [])
        let strip = with.text.spaced.replacingOccurrences(of: " Queue Pin Hide Reply", with: "").replacingOccurrences(of: " Pin Hide", with: "")
        #expect(strip == without.text.spaced)
    }
}
