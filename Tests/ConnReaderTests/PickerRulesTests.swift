import Testing
import Foundation
@testable import ConnReader

/// The header's conversation picker and count line (slice C2): the page's own cases from `setup/transcript-reader/picker.test.js` (sections, part, starOf,
/// label, the star order, indexOf by id) and `copy.test.js` (`summaryLine`), run on the native rules.
@Suite("Native reader: the picker's rules") struct PickerRulesTests {
    func entry(_ id: String, _ pane: String?, ids: [String] = [], turns: Int = 3, needs: Int = 0, last: Double = 0) -> LiveIndex.Entry {
        LiveIndex.Entry(id: id, ids: ids, object: "s/\(id).json", stamp: "1", pane: pane, turns: turns, needs: needs, last: last)
    }
    func ids(_ s: [PickerSection], _ part: PickerPart) -> [String] { s.first { $0.part == part }?.rows.map(\.id) ?? [] }

    // MARK: Sections

    @Test func aConversationNoPaneRunsLeavesTheRunningPartKeepingTheListOrder() {
        let list = [entry("a", "alpha"), entry("b", nil), entry("c", "gamma"), entry("d", nil)]
        let s = PickerRules.sections(list, starred: [])
        #expect(ids(s, .running) == ["a", "c"])
        #expect(ids(s, .closed) == ["b", "d"], "a conversation never seen in a pane runs nowhere")
        #expect(PickerRules.sections([], starred: []).isEmpty)
        #expect(s.flatMap(\.rows).map(\.id) == ["a", "c", "b", "d"], "with no star the order is running, then closed, each in the list's order")
        #expect(s.map(\.title) == ["Running \u{00B7} 2", "Closed panes \u{00B7} 2"])
    }

    @Test func aPaneThatClosedIsClosedEvenThoughTheReaderKeepsItsLabel() {
        let gone = LiveIndex.Entry(id: "g", object: "s/g.json", stamp: "1", pane: "worker-gone", paneLive: false, turns: 3)
        let live = entry("l", "worker-live")
        var asked: [String] = []
        let s = PickerRules.sections([gone, live], starred: [], status: { asked.append($0.id); return "working" })
        #expect(ids(s, .running) == ["l"] && ids(s, .closed) == ["g"], "the page reads pane.live, not the label's presence")
        #expect(s[1].rows[0].text == "worker-gone \u{00B7} 3 turns", "it keeps its label, with no state word")
        #expect(asked == ["l"])
        #expect(PickerRules.part(of: gone, starred: []) == .closed && PickerRules.part(of: gone, starred: ["g"]) == .starred)
        // Two of one label, one live and one closed, are in different parts, so neither shows its id.
        let twin = LiveIndex.Entry(id: "t", object: "s/t.json", stamp: "1", pane: "worker-live", paneLive: false)
        #expect(PickerRules.sections([live, twin], starred: []).flatMap(\.rows).map(\.text) == ["worker-live \u{00B7} 3 turns", "worker-live \u{00B7} 0 turns"])
    }

    @Test func theIndexsPaneRecordSaysWhetherThePaneIsLive() throws {
        func entry(_ pane: String) throws -> LiveIndex.Entry {
            let json = "{\"as_of\": 1, \"conversations\": [{\"id\": \"a\", \"object\": \"s/a.json\", \"pane\": \(pane)}]}"
            return try #require(JSONDecoder().decode(LiveIndex.self, from: Data(json.utf8)).conversations.first)
        }
        #expect(try entry("\"alpha\"").paneLive && (try entry("\"alpha\"").pane) == "alpha", "a plain label is a live pane (older readers, the fixture)")
        let live = try entry("{\"label\": \"alpha\", \"live\": true}")
        #expect(live.pane == "alpha" && live.paneLive)
        let closed = try entry("{\"label\": \"alpha\", \"title\": \"t\", \"live\": false}")
        #expect(closed.pane == "alpha" && !closed.paneLive, "the reader keeps the label of a pane that closed, with live: false")
        let undated = try entry("{\"label\": \"alpha\"}")
        #expect(undated.pane == "alpha" && undated.paneLive, "a record that says nothing is read as a plain label")
        #expect(try entry("{\"name\": \"beta\", \"live\": 0}").pane == "beta" && !(try entry("{\"name\": \"beta\", \"live\": 0}").paneLive), "a number for live is read as the reader's own loose flags are")
        #expect(try entry("null").pane == nil && (try entry("null").paneLive))
    }

    @Test func aBlankLabelIsNoPane() {
        let s = PickerRules.sections([entry("a", ""), entry("b", "beta")], starred: [])
        #expect(ids(s, .running) == ["b"] && ids(s, .closed) == ["a"])
    }

    @Test func starredConversationsFormTheTopGroupOnceEachAndLeaveTheOthers() {
        let list = [entry("a", "alpha"), entry("b", "beta"), entry("c", "gamma"), entry("d", nil), entry("e", "epsilon")]
        // c runs in a pane and d in none: both are starred. a, b and e run in panes and are not.
        let s = PickerRules.sections(list, starred: ["c", "d"])
        #expect(ids(s, .starred) == ["c", "d"], "a running one and a closed one are both starred")
        #expect(ids(s, .running) == ["a", "b", "e"], "a starred conversation is not listed again under running")
        #expect(ids(s, .closed).isEmpty)
        #expect(s.flatMap(\.rows).count == list.count)
        #expect(ids(PickerRules.sections(list, starred: ["a", "b", "c", "d", "e"]), .starred) == ["a", "b", "c", "d", "e"])
        #expect(s.first?.title == "Starred \u{00B7} 2")
    }

    @Test func starredWinsOverRunningAndRunningOverClosed() {
        let e = entry("a", "alpha")
        #expect(PickerRules.part(of: e, starred: ["a"]) == .starred)
        #expect(PickerRules.part(of: e, starred: []) == .running)
        #expect(PickerRules.part(of: entry("a", nil), starred: []) == .closed)
    }

    @Test func aStarNamesAConversationUnderAnyIdItHasHad() {
        let moved = entry("new-id", "alpha", ids: ["new-id", "old-id"])
        let plain = entry("solo", "beta")
        #expect(PickerRules.starOf(moved, in: ["old-id"]) == "old-id", "starred before a /clear moved it")
        #expect(PickerRules.starOf(moved, in: ["new-id"]) == "new-id")
        #expect(PickerRules.starOf(plain, in: ["solo"]) == "solo", "a conversation with no id history is its own")
        #expect(PickerRules.starOf(plain, in: ["old-id"]) == nil)
        #expect(PickerRules.starOf(moved, in: []) == nil)
        #expect(PickerRules.starOf(entry("only", "x", ids: ["older"]), in: ["only"]) == "only", "an id list that leaves the id out still names the conversation by it")
    }

    @Test func theStarredGroupIsInTheOrderOfTheStarsTheListOrderBreakingATie() {
        let list = [entry("a", "alpha"), entry("b", "beta"), entry("c", "gamma"), entry("d", nil), entry("e", "epsilon")]
        // The first star is first: c was starred last, d next, a first (newest star first, as the app gives them).
        let s = PickerRules.sections(list, starred: ["c", "d", "a"])
        #expect(ids(s, .starred) == ["c", "d", "a"])
        #expect(ids(s, .running) == ["b", "e"])
        // With the order the list has, a star the list does not hold changes nothing.
        #expect(ids(PickerRules.sections(list, starred: ["gone", "a", "c"]), .starred) == ["a", "c"])
        // A conversation named by an older id of its chain takes that star's place.
        let moved = [entry("a", "alpha"), entry("new-id", "moved", ids: ["new-id", "old-id"])]
        #expect(ids(PickerRules.sections(moved, starred: ["old-id", "a"]), .starred) == ["new-id", "a"])
    }

    @Test func runningAndClosedAreNewestFirstTheListOrderBreakingATie() {
        let list = [entry("a", "alpha", last: 10), entry("b", "beta", last: 30), entry("c", "gamma", last: 30), entry("d", nil, last: 5), entry("e", nil, last: 50)]
        let s = PickerRules.sections(list, starred: [])
        #expect(ids(s, .running) == ["b", "c", "a"])
        #expect(ids(s, .closed) == ["e", "d"])
    }

    // MARK: Labels

    @Test func twoConversationsOfOnePartWithOneLabelAreToldApartByTheirIds() {
        let list = [entry("abcdef0123", "dup"), entry("zyxwvu9876", "dup"), entry("lonely1234", "solo")]
        let t = PickerRules.sections(list, starred: []).flatMap(\.rows).map(\.text)
        #expect(t == ["dup \u{00B7} abcdef01 \u{00B7} 3 turns", "dup \u{00B7} zyxwvu98 \u{00B7} 3 turns", "solo \u{00B7} 3 turns"])
    }

    @Test func aStarredConversationAndAnUnstarredOneWithTheSameLabelAreInDifferentPartsSoNeitherShowsItsId() {
        let list = [entry("a-one", "dup"), entry("b-two", "dup")]
        let s = PickerRules.sections(list, starred: ["a-one"])
        #expect(s.flatMap(\.rows).map(\.text) == ["dup \u{00B7} 3 turns", "dup \u{00B7} 3 turns"])
        // Both in the starred group tell apart again.
        let both = PickerRules.sections(list, starred: ["a-one", "b-two"]).flatMap(\.rows).map(\.text)
        #expect(both == ["dup \u{00B7} a-one \u{00B7} 3 turns", "dup \u{00B7} b-two \u{00B7} 3 turns"])
    }

    @Test func aRunningConversationShowsItsLabelAloneWhateverClosedOnesShareIt() {
        let list = [entry("6b2d", "leader-platformkit"), entry("95b4", nil), entry("x", "other")]
        let rows = PickerRules.sections(list, starred: []).flatMap(\.rows)
        #expect(rows.first { $0.id == "6b2d" }?.text == "leader-platformkit \u{00B7} 3 turns")
        #expect(rows.first { $0.id == "95b4" }?.text == "95b4 \u{00B7} 3 turns", "a conversation never seen in a pane has no label, so it goes by its id")
    }

    @Test func aConversationWithNoLabelHasOnlyItsIdToGoBy() {
        let rows = PickerRules.sections([entry("0123456789abcdef", nil)], starred: []).flatMap(\.rows)
        #expect(rows.map(\.text) == ["01234567 \u{00B7} 3 turns"])
    }

    @Test func aRowSaysTheAgentsStateTheTurnsAndWhatNeedsYou() {
        let list = [entry("a", "alpha", turns: 1, needs: 0), entry("b", "beta", turns: 40, needs: 2), entry("c", nil)]
        var asked: [String] = []
        let rows = PickerRules.sections(list, starred: [], status: { asked.append($0.id); return $0.id == "b" ? "needs you" : nil }).flatMap(\.rows)
        #expect(rows.map(\.text) == ["alpha \u{00B7} 1 turn", "needs you \u{00B7} beta \u{00B7} 40 turns \u{00B7} 2 need you", "c \u{00B7} 3 turns"])
        #expect(!asked.contains("c"), "the agent's state is asked only of a conversation a live pane runs")
    }

    @Test func theConversationOnScreenIsCheckedUnderAnyIdItHas() {
        let list = [entry("new-id", "alpha", ids: ["new-id", "old-id"]), entry("b", "beta")]
        let s = PickerRules.sections(list, starred: [], current: "old-id").flatMap(\.rows)
        #expect(s.map(\.checked) == [true, false])
        #expect(PickerRules.sections(list, starred: []).flatMap(\.rows).allSatisfy { !$0.checked })
    }

    // MARK: A choice names an id

    @Test func aChoiceHoldsTheIdAndIsFoundWhereverTheListHasMovedIt() {
        let before = [entry("a", "alpha"), entry("b", "beta"), entry("c", "gamma"), entry("d", "delta")]
        #expect(PickerRules.entry(named: "c", in: before)?.id == "c")
        // A reply in "d" puts it first: the menu held open still offers "c" by what it drew.
        let after = [before[3], before[0], before[1], before[2]]
        #expect(PickerRules.entry(named: "c", in: after)?.id == "c")
        #expect(PickerRules.entry(named: "gone", in: after) == nil, "a conversation no longer in the list is none")
        #expect(PickerRules.entry(named: "a", in: []) == nil)
    }

    @Test func aConversationThatAClearGaveANewerIdIsStillFoundByAnIdItHad() {
        let list = [entry("new", "alpha", ids: ["new", "old"]), entry("other", "beta")]
        #expect(PickerRules.entry(named: "old", in: list)?.id == "new")
        #expect(PickerRules.entry(named: "new", in: list)?.id == "new")
        let two = [entry("old", "x"), entry("z", "y", ids: ["z", "old"])]
        #expect(PickerRules.entry(named: "old", in: two)?.id == "old", "the conversation called by that id comes before one that only had it")
    }

    // MARK: The count line

    @Test func theCountLineDropsEveryCountThatIsZero() {
        #expect(PickerRules.countLine(turns: 11, counts: TurnCounts(fromYou: 6, wakeUps: 4, needYou: 4)) == "11 turns \u{00B7} 6 from you \u{00B7} 4 wake-ups folded \u{00B7} 4 need you")
        #expect(PickerRules.countLine(turns: 2, counts: TurnCounts(fromYou: 1)) == "2 turns \u{00B7} 1 from you")
        #expect(PickerRules.countLine(turns: 1, counts: TurnCounts()) == "1 turn")
        #expect(PickerRules.countLine(turns: 0, counts: TurnCounts()) == "0 turns")
        #expect(PickerRules.countLine(turns: 3009, counts: nil) == "3009 turns", "with no counts (the rest is still building) only the total")
        #expect(PickerRules.countLine(turns: 9, counts: TurnCounts(fromYou: 1, fromFirstmate: 2, fromOtherSessions: 3, wakeUps: 4, needYou: 5))
                == "9 turns \u{00B7} 1 from you \u{00B7} 2 from Firstmate \u{00B7} 3 from other sessions \u{00B7} 4 wake-ups folded \u{00B7} 5 need you")
    }

    @Test func theCountsFollowWhoBeganEachTurnAndWhatWaitsOnYou() {
        func t(_ uid: String, _ source: String, folded: Bool = false, ask: Bool = false, settled: Bool = false) -> Turn {
            Turn(uid: uid, verdict: ask ? "needs-you" : "none", askState: settled ? "settled" : (ask ? "open" : ""), source: source, folded: folded)
        }
        let turns = [t("1", "captain"), t("2", "captain"), t("3", "firstmate", ask: true), t("4", "peer"), t("5", "wake", folded: true, ask: true), t("6", "wake", folded: true),
                     t("7", "firstmate", ask: true, settled: true), t("8", "")]
        #expect(PickerRules.counts(turns) == TurnCounts(fromYou: 2, fromFirstmate: 2, fromOtherSessions: 1, wakeUps: 2, needYou: 2))
        #expect(PickerRules.counts([]) == TurnCounts())
    }

    @Test func aNarrowHeaderGetsTheLineInShorterFormsTheLongestFirst() {
        let c = TurnCounts(fromYou: 10, fromFirstmate: 10, fromOtherSessions: 5, wakeUps: 15, needYou: 3)
        #expect(PickerRules.countLines(turns: 40, counts: c) == [
            "40 turns \u{00B7} 10 from you \u{00B7} 10 from Firstmate \u{00B7} 5 from other sessions \u{00B7} 15 wake-ups folded \u{00B7} 3 need you",
            "40 turns \u{00B7} 10 from you \u{00B7} 3 need you", "40 turns \u{00B7} 3 need you", "40 turns"])
        #expect(PickerRules.countLines(turns: 2, counts: TurnCounts(fromYou: 1)) == ["2 turns \u{00B7} 1 from you", "2 turns"], "a form that equals the one before it is left out")
        #expect(PickerRules.countLines(turns: 3009, counts: nil) == ["3009 turns"])
        #expect(PickerRules.countLines(turns: 1, counts: TurnCounts()) == ["1 turn"])
    }

    // MARK: The star

    @Test func onlyAnIdTheReaderAcceptsIsEverPosted() {
        #expect(PickerRules.validConv("00000000-0000-4000-8000-000000000001"))
        #expect(PickerRules.validConv("a_B-9"))
        #expect(!PickerRules.validConv(""))
        #expect(!PickerRules.validConv("has space"))
        #expect(!PickerRules.validConv("a/b"))
        #expect(!PickerRules.validConv("line\n"))
        #expect(!PickerRules.validConv(String(repeating: "a", count: 65)))
        #expect(PickerRules.validConv(String(repeating: "a", count: 64)))
    }
}
