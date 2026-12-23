import Testing
import Foundation
@testable import ConnReader

/// How a reply's mention of another session is found: the reader page's rules (`setup/transcript-reader/sessionrefs.test.js`), with this
/// slice's cases (a short label, a reply naming itself, two conversations with one label, a hand-written scan that agrees with the page's
/// regular expression).
@Suite("Native reader: references to other sessions") struct SessionRefsTests {
    func id(_ n: Int) -> String {
        let a = String(String(repeating: String(n), count: 8).prefix(8)), b = String(String(repeating: String(n), count: 12).prefix(12))
        return "\(a)-aaaa-4aaa-8aaa-\(b)"
    }
    func session(_ n: Int, _ label: String?, ids: [String]? = nil, last: Double = 0) -> LiveIndex.Entry {
        LiveIndex.Entry(id: id(n), ids: ids ?? [id(n)], object: "s/\(id(n)).json", stamp: "1", pane: label, last: last)
    }
    var sessions: [LiveIndex.Entry] {
        [session(1, "fm-2026-11-06-demo-reading-output-sync-run"), session(2, "leader-demo"), session(3, "big-boss"), session(4, "1"), session(5, "Claude Code"),
         session(6, "personal"), session(7, nil), session(8, "fm-reader-fix-batch")]
    }
    func found(_ text: String, _ list: [LiveIndex.Entry]? = nil, skip: [String] = [], rank: ((LiveIndex.Entry) -> (Int, Double))? = nil) -> [[String]] {
        let index = SessionRefs.index(list ?? sessions, skip: skip, rank: rank ?? { _ in (0, 0) })
        let ns = text as NSString
        return SessionRefs.scan(text, index).map { [ns.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)), $0.id] }
    }

    @Test func aTabLabelInAReplyLinksToTheConversationThatPaneRunsAsTheSentenceReadsOn() {
        let text = "The nightly copy: this is the time-limited item. The worker is waiting in its tab, fm-2026-11-06-demo-reading-output-sync-run."
        #expect(found(text) == [["fm-2026-11-06-demo-reading-output-sync-run", id(1)]])
    }

    @Test func aRoleNameIsATabLabelTooAndSeveralReferencesInOneTextEachLink() {
        #expect(found("Ask leader-demo, then tell big-boss and leader-demo again") == [["leader-demo", id(2)], ["big-boss", id(3)], ["leader-demo", id(2)]])
    }

    @Test func textTheReaderDoesNotListIsLeftAloneNoLinkThatGoesNowhere() {
        #expect(found("The tab fm-no-such-tab-anywhere and leader-ops are not on the reader").isEmpty)
        #expect(found("nothing here at all").isEmpty)
    }

    @Test func aLabelIsAWholeWordALongerNameThatHoldsItOrOneItStartsIsNotAMatch() {
        #expect(found("leader-demo-two and my-leader-demo and leader-demo_x").isEmpty)
        #expect(found("(leader-demo), \"leader-demo\"; leader-demo: leader-demo?") == Array(repeating: ["leader-demo", id(2)], count: 4))
    }

    @Test func aPathAFileNameAnAddressOrAHandleThatHoldsALabelIsNotAReference() {
        #expect(found("see /Users/x/leader-demo/notes.md and leader-demo/data").isEmpty)
        #expect(found("open leader-demo.md or leader-demo.log").isEmpty)
        #expect(found("mail a@leader-demo and #leader-demo and key=leader-demo").isEmpty)
        #expect(found("The tab is leader-demo. Next sentence.") == [["leader-demo", id(2)]])
    }

    @Test func aLabelThatReadsLikeOrdinaryWordsIsNeverLinkedShortOnesOneWordOneWithASpace() {
        #expect(!SessionRefs.eligible("1") && !SessionRefs.eligible("personal") && !SessionRefs.eligible("Claude Code") && !SessionRefs.eligible("a-b"))
        #expect(SessionRefs.eligible("big-boss") && SessionRefs.eligible("crew_1x"))
        // Six characters is the least: a "-" or "_" in five is still prose.
        #expect(!SessionRefs.eligible("ab-cd") && SessionRefs.eligible("ab-cde") && !SessionRefs.eligible("-abcde") && !SessionRefs.eligible("abcde-") && !SessionRefs.eligible("ab.cde-f"))
        #expect(found("the personal tab, tab 1, and Claude Code").isEmpty)
    }

    @Test func twoConversationsWithOneLabelTheOneAPaneRunsNowThenTheOneWithTheNewestTurn() {
        let two = [session(1, "leader-demo"), session(2, "leader-demo"), session(3, "leader-demo")]
        let last = [id(1): 100.0, id(2): 300.0, id(3): 200.0]
        #expect(found("leader-demo", two, rank: { (0, last[$0.id] ?? 0) }) == [["leader-demo", id(2)]])
        #expect(found("leader-demo", two, rank: { ($0.id == id(3) ? 1 : 0, last[$0.id] ?? 0) }) == [["leader-demo", id(3)]])
        // The picker's own rank: an entry with a pane first, then the newest turn.
        let mixed = [LiveIndex.Entry(id: id(1), ids: [id(1)], object: "s/1.json", stamp: "1", pane: nil, last: 900), session(2, "leader-demo", last: 100)]
        #expect(found("leader-demo", mixed, rank: SessionRefs.pickerRank) == [["leader-demo", id(2)]])
        let both = [session(1, "leader-demo", last: 100), session(2, "leader-demo", last: 300)]
        #expect(found("leader-demo", both, rank: SessionRefs.pickerRank) == [["leader-demo", id(2)]])
    }

    @Test func aReplyThatNamesItsOwnConversationDoesNotLinkToIt() {
        #expect(found("I am leader-demo and the other is big-boss", skip: [id(2)]) == [["big-boss", id(3)]])
        let chain = [LiveIndex.Entry(id: id(2), ids: [id(1), id(2)], object: "s/2.json", stamp: "1", pane: "leader-demo")]
        #expect(found("leader-demo", chain, skip: [id(1)]).isEmpty)
        #expect(found("leader-demo and \(id(1))", chain, skip: [id(2)]).isEmpty, "any id of the conversation on screen is its own")
    }

    @Test func aFullSessionIdLinksAndItsFirstCharactersLinkOnlyWhenTheTextSaysSessionOrIsTheWholeCodeSpan() {
        #expect(found("the log of \(id(8)) is open") == [[id(8), id(8)]])
        #expect(found("see session 88888888 for it") == [["88888888", id(8)]])
        #expect(found("see Sessions  88888888 and SESSION\t88888888") == [["88888888", id(8)], ["88888888", id(8)]])
        #expect(found("see 88888888 for it").isEmpty)
        #expect(found("see session 99999999 for it").isEmpty)
        #expect(found("see xsession 88888888 and sessions88888888 and sessionless 88888888").isEmpty)
        let index = SessionRefs.index(sessions)
        #expect(SessionRefs.whole("88888888", index) == id(8))
        #expect(SessionRefs.whole("  leader-demo ", index) == id(2))
        #expect(SessionRefs.whole("fm-reader-fix-batch --force", index) == nil)
        #expect(SessionRefs.whole("", index) == nil)
    }

    @Test func anIdThatTwoConversationsShareTheStartOfIsNeverGuessed() {
        let a = "12345678-aaaa-4aaa-8aaa-aaaaaaaaaaaa", b = "12345678-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let two = [LiveIndex.Entry(id: a, ids: [a], object: "a", stamp: "1"), LiveIndex.Entry(id: b, ids: [b], object: "b", stamp: "1")]
        let index = SessionRefs.index(two)
        #expect(SessionRefs.whole("12345678", index) == nil)
        #expect(SessionRefs.whole("12345678-aaaa", index) == a)
        #expect(SessionRefs.whole("12345678aaaa", index) == a, "the dashes of an id are not needed")
    }

    @Test func anOlderSessionOfAConversationNamesThatConversation() {
        let chain = [LiveIndex.Entry(id: id(2), ids: [id(1), id(2)], object: "s/2.json", stamp: "1", pane: "leader-demo")]
        #expect(found("from \(id(1))", chain) == [[id(1), id(2)]])
    }

    @Test func anEmptyListAndAPageWithNoPanesLinkNothingAndDoNotThrow() {
        #expect(SessionRefs.scan("leader-demo", SessionRefs.index([])).isEmpty)
        #expect(SessionRefs.scan("leader-demo", .empty).isEmpty)
        #expect(!SessionRefs.index([]).any)
        #expect(found("leader-demo", [session(7, nil)]).isEmpty)
        #expect(SessionRefs.scan("", SessionRefs.index(sessions)).isEmpty)
        // An entry with no ids of its own lists its id.
        let bare = [LiveIndex.Entry(id: id(5), ids: [], object: "s.json", stamp: "1", pane: "crew-five-tab")]
        #expect(found("see \(id(5)) and crew-five-tab", bare) == [[id(5), id(5)], ["crew-five-tab", id(5)]])
    }

    @Test func theSignatureChangesWhenALabelAnIdOrTheConversationOnScreenChangesAndNotOtherwise() {
        let base = SessionRefs.index(sessions, skip: [id(2)]).signature
        #expect(base == SessionRefs.index(sessions.reversed(), skip: [id(2)]).signature, "the order of the list is not part of it")
        #expect(base != SessionRefs.index(sessions, skip: [id(3)]).signature)
        #expect(base != SessionRefs.index(sessions + [session(9, "fm-brand-new-tab")], skip: [id(2)]).signature)
        #expect(base != SessionRefs.index(sessions.map { $0.id == id(2) ? session(2, "leader-ops") : $0 }, skip: [id(2)]).signature)
        // A poll that only moved a turn count or the newest time changes nothing.
        let moved = sessions.map { LiveIndex.Entry(id: $0.id, ids: $0.ids, object: $0.object, stamp: "2", pane: $0.pane, turns: 99, needs: 3, last: 5) }
        #expect(base == SessionRefs.index(moved, skip: [id(2)]).signature)
        // A conversation that gains an older session changes it.
        #expect(base != SessionRefs.index(sessions.map { $0.id == id(3) ? session(3, "big-boss", ids: [id(3), id(9)]) : $0 }, skip: [id(2)]).signature)
    }

    // MARK: The hand-written scan against the page's regular expression

    /// The page's `scan`, written as it is there (TOKEN, then the context's three regular expressions) over the same index.
    func reference(_ text: String, _ index: SessionRefs.Index) -> [[String]] {
        guard index.any else { return [] }
        let ns = text as NSString
        let token = try! NSRegularExpression(pattern: "[A-Za-z0-9_][A-Za-z0-9_-]*")
        let before = try! NSRegularExpression(pattern: "[/\\\\.@#=]$"), after = try! NSRegularExpression(pattern: "^(?:[/\\\\@]|\\.[A-Za-z0-9])")
        let word = try! NSRegularExpression(pattern: "\\bsessions?\\s+$", options: .caseInsensitive)
        var out: [[String]] = []
        for m in token.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let start = m.range.location, end = start + m.range.length
            let b = ns.substring(with: NSRange(location: max(0, start - 1), length: start - max(0, start - 1)))
            let a = ns.substring(with: NSRange(location: end, length: min(2, ns.length - end)))
            func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }
            if hit(before, b) || hit(after, a) { continue }
            let w = ns.substring(with: NSRange(location: max(0, start - 12), length: start - max(0, start - 12)))
            if let t = SessionRefs.resolve(ns.substring(with: m.range), index, prefix: hit(word, w)) { out.append([ns.substring(with: m.range), t.id]) }
        }
        return out
    }

    @Test func theHandWrittenScanFindsExactlyWhatThePagesRegularExpressionFinds() {
        let index = SessionRefs.index(sessions)
        let texts = [
            "leader-demo", "leader-demo-", "-leader-demo", "-leader-demo-", "_leader-demo", "leader-demo_", "big-boss big-boss", "x big-boss", "big-boss x",
            "café big-boss", "big-bossé", "éleader-demo", "😀 big-boss 😀", "😀big-boss", "big-boss😀", "a\u{00A0}big-boss\u{00A0}b",
            "session 88888888", "Session\u{00A0}88888888", "sessions\n88888888", "session88888888", "session 88888888x", "a session 88888888.", "session 88888888.md", "session 88888888/",
            "see \(id(8)) and \(id(8).uppercased())", "\(id(3))x", "x\(id(3))", "\(id(3))-", "-\(id(3))",
            "fm-reader-fix-batch/fm-reader-fix-batch", "fm-reader-fix-batch.fm-reader-fix-batch", "fm-reader-fix-batch@fm-reader-fix-batch", "key=big-boss#big-boss",
            "ask `big-boss` or \"leader-demo\" or (fm-reader-fix-batch)", "\t\nleader-demo\r\n", "", " ", "-", "_", "a-b-c-d-e-f-g-h",
        ]
        for t in texts { #expect(found(t) == reference(t, index), "\(t.debugDescription)") }
        // A longer text made of every one of them.
        let all = texts.joined(separator: " ")
        #expect(found(all) == reference(all, index))
    }

    @Test func whatAReplyCouldNameIsKeptWhateverTheIndexSays() {
        var names: [String] = []
        let u = Array("see leader-demo and session 88888888 and a-b and read-only and \(id(3)) and 12345678".utf16)
        SessionRefs.words(in: u) { _, _, token, prefix in names.append(prefix ? "~" + token : token) }
        #expect(names == ["leader-demo", "~88888888", "read-only", id(3)], "label-shaped words, the start of an id after session and a full id; not a-b or a bare number")
        #expect(SessionRefs.wholeName(" leader-demo ") == "~leader-demo" && SessionRefs.wholeName("ls -la") == nil && SessionRefs.wholeName("88888888") == "~88888888")
        let index = SessionRefs.index(sessions)
        #expect(SessionRefs.resolve(name: "~88888888", index) == id(8) && SessionRefs.resolve(name: "88888888", index) == nil && SessionRefs.resolve(name: "leader-demo", index) == id(2))
    }
}

/// The cost of reading the start of an id (a commit id, a date or an epoch number in a code span is one too): found through a table of the ids' first
/// eight characters, not by walking every id of the fleet for each one (found by the slice's code review).
@Suite("Native reader: the cost of reading the start of an id") struct SessionRefsPrefixCostTests {
    @Test func aThousandCodeSpansOfCommitIdsAgainstAThousandConversationsResolveInMilliseconds() {
        let entries = (0..<1000).map { n -> LiveIndex.Entry in
            let head = String(format: "%08x", 0x1000_0000 + n * 977)
            let id = "\(head)-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
            return LiveIndex.Entry(id: id, ids: [id], object: "s/\(n).json", stamp: "1", pane: "fm-fleet-tab-\(n)", last: Double(n))
        }
        let index = SessionRefs.index(entries, rank: SessionRefs.pickerRank)
        let tokens = (0..<1000).map { String(format: "%08x", 0x7000_0000 + $0 * 4099) }
        let t = ProcessInfo.processInfo.systemUptime
        var linked = 0
        for token in tokens where SessionRefs.whole(token, index) != nil { linked += 1 }
        let ms = (ProcessInfo.processInfo.systemUptime - t) * 1000
        print("1,000 hex code spans against 1,000 conversations: \(String(format: "%.1f", ms)) ms")
        #expect(linked == 0)
        #expect(ms < 150, "\(ms) ms: the start of an id is looked up, not searched for among every id")
        // What the table must still find: the start of exactly one id, with and without the dashes, and not a start that two ids share.
        let one = entries[10].id
        #expect(SessionRefs.whole(String(one.prefix(8)), index) == one && SessionRefs.whole(String(one.prefix(13)), index) == one)
        #expect(SessionRefs.whole(String(one.prefix(8)) + "aaaa", index) == one && SessionRefs.whole(String(one.prefix(9)), index) == one)
        #expect(SessionRefs.whole("1234567", index) == nil && SessionRefs.whole("ffffffff", index) == nil)
    }
}
