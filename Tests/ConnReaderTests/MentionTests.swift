import Testing
import Foundation
@testable import ConnReader

/// Every case of the page's `mention.test.js`, on the same invented names.
@Suite("Message bar: the @ list rules") struct MentionTests {
    typealias M = Mention
    func S(_ name: String, _ live: Bool = false, _ harness: String = "claude", _ pending: Int = 0) -> MentionSession { MentionSession(name: name, harness: harness, live: live, pending: pending) }
    func names(_ rows: [MentionRow]) -> [String] { rows.map(\.name) }
    func tok(_ t: MentionToken?) -> [String]? { t.map { ["\($0.start)", "\($0.end)", $0.query] } }
    var sessions: [MentionSession] {
        [S("co-op-research"), S("co-op-learning"), S("camper", true, "conn"), S("corebrain-dev", true), S("extra-big-boss", true),
         S("teach-camper", true), S("wks-fleet-messaging-churn"), S("research"), S("Research-notes")]
    }

    @Test func anAtWordIsFoundAtTheStartAfterASpaceALineBreakAndAfterABracketOrQuote() {
        #expect(tok(M.find("@cam", caret: 4)) == ["0", "4", "cam"])
        #expect(tok(M.find("ask @cam", caret: 8)) == ["4", "8", "cam"])
        #expect(tok(M.find("hello\n@cam", caret: 10)) == ["6", "10", "cam"])
        #expect(tok(M.find("hello\t@cam", caret: 10)) == ["6", "10", "cam"])
        #expect(tok(M.find("(@cam", caret: 5)) == ["1", "5", "cam"])
        #expect(tok(M.find("[\"@cam", caret: 6)) == ["2", "6", "cam"])
        #expect(tok(M.find("'@cam", caret: 5)) == ["1", "5", "cam"])
    }

    @Test func theWordIsTheWholeNameAlsoTheLettersAfterTheCaret() {
        #expect(M.find("@camper", caret: 7)?.word == "camper")
        #expect(M.find("@camper", caret: 4)?.word == "camper")
        #expect(M.find("@camper", caret: 1)?.word == "camper")
        #expect(M.find("ask @cam now", caret: 8)?.word == "cam")
        #expect(M.find("@camper-two.v2 next", caret: 3)?.word == "camper-two.v2")
        #expect(M.find("@", caret: 1)?.word == "")
    }

    @Test func aBareAtOpensTheListWithNothingTypedYet() {
        #expect(tok(M.find("@", caret: 1)) == ["0", "1", ""])
        #expect(tok(M.find("tell @", caret: 6)) == ["5", "6", ""])
    }

    @Test func theLettersOfANameDotsDashesUnderscoresAndDigitsArePartOfTheWord() {
        #expect(M.find("@co-op-research.v2_b3", caret: 21)?.query == "co-op-research.v2_b3")
    }

    @Test func anAddressACommandOrASecondAtNeverOpensTheList() {
        let address = "mail me at someone@host.example"
        #expect(M.find(address, caret: address.utf16.count) == nil)
        #expect(M.find("git@github.com:org/repo", caret: 10) == nil)
        #expect(M.find("@@cam", caret: 5) == nil)
        #expect(M.find("a/@cam", caret: 6) == nil)
        #expect(M.find("x@", caret: 2) == nil)
    }

    @Test func onlyThePartBeforeTheCaretCounts() {
        #expect(tok(M.find("@camper", caret: 4)) == ["0", "4", "cam"])
        #expect(M.find("@camper", caret: 0) == nil)
        #expect(tok(M.find("@camper", caret: 1)) == ["0", "1", ""])
        #expect(M.find("@camper now", caret: 8) == nil, "after the space the word is over")
        #expect(M.find("@camper, now", caret: 8) == nil)
        #expect(M.find("plain words", caret: 5) == nil)
        #expect(M.find("", caret: 0) == nil)
    }

    @Test func aCaretThatIsMissingOrOutOfRangeIsTakenAsTheEndOrTheStart() {
        #expect(tok(M.find("hi @cam", caret: nil)) == ["3", "7", "cam"])
        #expect(tok(M.find("hi @cam", caret: 99)) == ["3", "7", "cam"])
        #expect(M.find("hi @cam", caret: -5) == nil)
        #expect(M.find(nil, caret: 0) == nil)
    }

    @Test func aWordLongerThanAnyRegisteredNameOpensNothing() {
        let longest = "@" + String(repeating: "a", count: M.maxName)
        #expect(M.find(longest, caret: longest.utf16.count)?.query.count == M.maxName)
        let tooLong = "@" + String(repeating: "a", count: M.maxName + 1)
        #expect(M.find(tooLong, caret: tooLong.utf16.count) == nil)
    }

    @Test func offsetsAreUtf16UnitsSoAnEmojiBeforeTheAtDoesNotShiftThem() {
        let text = "\u{1F600} @cam"
        #expect(tok(M.find(text, caret: text.utf16.count)) == ["3", "7", "cam"])
    }

    @Test func nothingTypedListsEverySessionLiveFirstEachGroupByName() {
        #expect(names(M.rank(sessions, query: "")) == ["camper", "corebrain-dev", "extra-big-boss", "teach-camper", "co-op-learning", "co-op-research", "research", "Research-notes", "wks-fleet-messaging-churn"])
    }

    @Test func anExactNameComesFirstThenPrefixThenWordStartThenContains() {
        #expect(names(M.rank(sessions, query: "research")) == ["research", "Research-notes", "co-op-research"])
        let some = [S("abc-camp"), S("xcampx"), S("camp"), S("camper-two"), S("big-camper")]
        #expect(names(M.rank(some, query: "camp")) == ["camp", "camper-two", "abc-camp", "big-camper", "xcampx"])
    }

    @Test func insideOneKindLiveSessionsComeFirstAndTheRestFollowByName() {
        let some = [S("team-b"), S("team-a"), S("team-c", true), S("team-d", true)]
        #expect(names(M.rank(some, query: "team")) == ["team-c", "team-d", "team-a", "team-b"])
    }

    @Test func caseDoesNotMatterAndTheNameKeepsItsOwnCase() {
        #expect(names(M.rank(sessions, query: "CAMPER")) == ["camper", "teach-camper"])
        #expect(names(M.rank(sessions, query: "research-N")) == ["Research-notes"])
    }

    @Test func aNameThatDoesNotMatchIsNotListed() {
        #expect(M.rank(sessions, query: "zzz").isEmpty)
        #expect(M.rank([], query: "a").isEmpty)
    }

    @Test func aRowSaysWhichStretchOfTheNameMatched() {
        let row = M.rank([S("co-op-research", false, "claude", 2)], query: "res")[0]
        #expect(row == MentionRow(name: "co-op-research", harness: "claude", live: false, pending: 2, from: 6, to: 9))
        let all = M.rank([S("camper", true, "conn")], query: "")[0]
        #expect(all == MentionRow(name: "camper", harness: "conn", live: true, pending: 0, from: 0, to: 0))
    }

    @Test func aRowWithoutAUsableNameIsSkippedAndTheInputIsLeftAsItWas() {
        let json: [Any] = [["name": "good", "harness": "claude", "live": false], NSNull(), ["name": ""], ["harness": "claude"], ["name": 7],
                           ["name": "also-good", "live": "yes", "harness": 3, "pending": -4]]
        let rows = M.rank(M.sessions(from: json), query: "")
        #expect(names(rows) == ["also-good", "good"])
        #expect(rows[0] == MentionRow(name: "also-good", harness: "", live: false, pending: 0, from: 0, to: 0), "a live that is not true is not live")
        #expect(M.sessions(from: nil).isEmpty && M.sessions(from: "x").isEmpty)
    }

    @Test func aVeryLongRegistryIsCutToTheMostThatIsUsefulToScroll() {
        let many = (0..<(M.maxRows + 50)).map { S("session-" + String(format: "%04d", $0)) }
        #expect(M.rank(many, query: "").count == M.maxRows)
        #expect(M.rank(many, query: "session-0000")[0].name == "session-0000")
    }

    @Test func aPickReplacesTheAtWordWithTheNameAndASpace() {
        let t = M.find("ask @cam", caret: 8)!
        let r = M.insert("ask @cam", token: t, name: "camper")
        #expect(r.text == "ask @camper " && r.caret == 12 && r.inserted == "@camper ")
    }

    @Test func aPickInTheMiddleKeepsTheWordsAfterTheCaretAndAddsNoSecondSpace() {
        let text = "ask @cam about it"
        let r = M.insert(text, token: M.find(text, caret: 8)!, name: "camper")
        #expect(r.text == "ask @camper about it" && r.caret == 11 && r.inserted == "@camper")
        let tight = "ask @camabout"
        #expect(M.insert(tight, token: M.find(tight, caret: 8)!, name: "camper").text == "ask @camper about", "a word that touches the caret is kept, after a space")
        let line = "ask @cam\nnext"
        #expect(M.insert(line, token: M.find(line, caret: 8)!, name: "camper").text == "ask @camper\nnext")
    }

    @Test func aPickWithNothingTypedAfterTheAtGivesTheWholeName() {
        let r = M.insert("@", token: M.find("@", caret: 1)!, name: "corebrain-dev")
        #expect(r.text == "@corebrain-dev " && r.caret == 15 && r.inserted == "@corebrain-dev ")
    }

    @Test func theKeysDownUpEnterTabAndEscWorkTheList() {
        func key(_ k: String, ctrl: Bool = false) -> Mention.KeyAction? { M.keyAction(open: true, rows: 3, .init(k, ctrl: ctrl)) }
        #expect(key("ArrowDown") == .next && key("ArrowUp") == .prev && key("Enter") == .pick && key("Tab") == .pick && key("Escape") == .close)
        #expect(key("n", ctrl: true) == .next && key("p", ctrl: true) == .prev)
        #expect(key("a") == nil, "a letter goes to the box and narrows the list")
        #expect(key("ArrowLeft") == nil && key("Backspace") == nil)
    }

    @Test func shiftCmdCtrlAndAltKeepTheirOwnMeaningInTheBox() {
        for extra in [Mention.Press("Enter", shift: true), .init("Enter", ctrl: true), .init("Enter", meta: true), .init("Enter", alt: true)] {
            #expect(M.keyAction(open: true, rows: 3, extra) == nil)
        }
        #expect(M.keyAction(open: true, rows: 3, .init("ArrowDown", shift: true)) == nil)
        #expect(M.keyAction(open: true, rows: 3, .init("ArrowDown", meta: true)) == nil)
        #expect(M.keyAction(open: true, rows: 3, .init("Tab", shift: true)) == nil)
    }

    @Test func whileAnInputMethodIsComposingNoKeyBelongsToTheList() {
        for k in ["Enter", "ArrowDown", "Escape", "Tab"] { #expect(M.keyAction(open: true, rows: 3, .init(k, composing: true)) == nil, "\(k)") }
    }

    @Test func aClosedListAnswersNoKeyAndAListWithNoRowAnswersOnlyEsc() {
        #expect(M.keyAction(open: false, rows: 3, .init("Enter")) == nil)
        #expect(M.keyAction(open: false, rows: 3, .init("Escape")) == nil)
        #expect(M.keyAction(open: true, rows: 0, .init("Enter")) == nil)
        #expect(M.keyAction(open: true, rows: 0, .init("Tab")) == nil)
        #expect(M.keyAction(open: true, rows: 0, .init("ArrowDown")) == nil)
        #expect(M.keyAction(open: true, rows: 0, .init("Escape")) == .close)
    }

    @Test func theHighlightGoesRoundAtBothEndsAndStaysInsideTheList() {
        #expect(M.move(0, count: 3, "next") == 1 && M.move(2, count: 3, "next") == 0)
        #expect(M.move(0, count: 3, "prev") == 2 && M.move(2, count: 3, "prev") == 1)
        #expect(M.move(5, count: 3, "stay") == 2 && M.move(-1, count: 3, "stay") == 0)
        #expect(M.move(0, count: 0, "next") == -1 && M.move(0, count: 1, "next") == 0)
    }

    @Test func whatTheEmptyListSays() {
        typealias E = Mention.EmptyState
        #expect(M.emptyText(E(loading: true, query: "")) == "Loading registered sessions\u{2026}")
        #expect(M.emptyText(E(available: false, reason: "fm-session is not installed here.", query: "a")) == "fm-session is not installed here.")
        #expect(M.emptyText(E(available: false, query: "a")) == "The registered sessions could not be read.")
        #expect(M.emptyText(E()) == "No session is registered. A session registers with fm-session register.")
        #expect(M.emptyText(E(total: 9, query: "zzz")) == "No registered session matches @zzz.")
    }

    @Test func theEmptyListSaysWhenFmSessionIsSlowAndWhenNewerNamesAreBeingRead() {
        typealias E = Mention.EmptyState
        #expect(M.emptyText(E(loading: true, slow: true, query: "demo")) == "Still reading the registered sessions, fm-session is slow right now\u{2026}")
        #expect(M.emptyText(E(slow: true, reading: true, total: 9, query: "zzz")) == "No registered session matches @zzz. Looking for newer ones\u{2026}")
        #expect(M.emptyText(E(reading: true)) == "No session is registered. A session registers with fm-session register. Looking for newer ones\u{2026}")
        #expect(M.emptyText(E(reading: false, total: 9, query: "zzz")) == "No registered session matches @zzz.")
        #expect(M.emptyText(E(reading: true, available: false, reason: "fm-session could not list the registered sessions.", query: "a")) == "fm-session could not list the registered sessions.")
    }

    @Test func aLongNameIsFoundByHowItStartsAWordOfItLettersInsideAWordAndByCapitals() {
        let name = "demo-2026-11-19-demo-my-garden-paper-hidden-casting"
        var many = [S(name, true)]
        for n in 1...40 { many.append(S("lab-session-" + String(format: "%02d", n), n % 3 == 0)) }
        let typed = "the @demo"
        let token = M.find(typed, caret: typed.utf16.count)!
        #expect(tok(token) == ["4", "9", "demo"])
        #expect(names(M.rank(many, query: token.query)) == [name], "starts with it")
        for q in ["hidden", "garden", "paper", "asting", "DEMO", "my-gar", "2026-11-19", name] { #expect(names(M.rank(many, query: q)) == [name], "\(q)") }
        #expect(M.rank(many, query: "demo")[0] == MentionRow(name: name, harness: "claude", live: true, pending: 0, from: 0, to: 4), "the first four letters are the marked ones")
        #expect(M.rank(many, query: "garden")[0].from == "demo-2026-11-19-demo-my-".count, "a word in the middle is marked where it is")
    }

    @Test func aScreenReaderHearsTheNameTheHarnessAndWhetherItIsLive() {
        #expect(M.describe(MentionRow(name: "camper", harness: "conn", live: true, pending: 0, from: 0, to: 0)) == "camper, conn, live")
        #expect(M.describe(MentionRow(name: "co-op-research", harness: "", live: false, pending: 0, from: 0, to: 0)) == "co-op-research, session, not live")
    }

    @Test func aWalkOfTypingPickingAndSendingEndsWithPlainAtNameText() {
        var text = "ask ", caret = 4
        text += "@"; caret += 1
        #expect(M.rank(sessions, query: M.find(text, caret: caret)!.query).count == sessions.count)
        text += "teach"; caret += 5
        let token = M.find(text, caret: caret)!
        let rows = M.rank(sessions, query: token.query)
        #expect(names(rows) == ["teach-camper"])
        let done = M.insert(text, token: token, name: rows[0].name)
        #expect(done.text.trimmingCharacters(in: .whitespaces) == "ask @teach-camper")
        #expect(M.find(done.text, caret: done.caret) == nil, "after a pick the list stays shut")
    }
}
