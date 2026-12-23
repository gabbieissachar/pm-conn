import Testing
import Foundation
@testable import ConnReader

/// Slice Q5 part B: the page's search rules, ported (`Text/FindRules.swift`), held to what the page's own `find.js` answers for made-up conversations
/// (`FindParityData`, written by `tools/find-parity.js`), and to the cases of the page's own `find.test.js`.
@Suite("Native reader: the page's search rules") struct FindRulesTests {
    // MARK: The page's data

    struct Step: Decodable { let s: String?; let c: String?; let p: String?; let f: Int? }
    struct Exchange: Decodable {
        let uid: String?; let source: String?; let label: String?; let input: String?; let reply: String?; let narration: [String]?; let delivered: [String]?
        let `repeat`: Bool?; let verdict: String?; let ask_state: String?; let at: Double?; let reply_at: Double?; let folded: Bool?; let steps: [Step]?
    }
    struct Session: Decodable { let id: String; let exchanges: [Exchange] }
    struct PartRow: Decodable { let key: String; let who: String; let label: String; let at: Double?; let needs: Bool; let folded: Bool; let text: String; let low: String; let failedLow: String }
    struct Parts: Decodable { let conv: String; let parts: [PartRow] }
    struct Hit: Decodable { let conv: String; let key: String; let count: Int }
    struct Search: Decodable { let query: String; let who: String; let scope: String; let conv: String?; let hits: [Hit] }
    struct PiecePage: Decodable { let text: String; let hit: Bool }
    struct Cut: Decodable { let before: Bool; let after: Bool }
    struct Snippet: Decodable { let query: String; let conv: String; let key: String; let pieces: [PiecePage]; let cut: Cut }
    struct Fold: Decodable { let text: String; let folded: String }
    struct Query: Decodable { let query: String; let terms: [String]; let ok: Bool }
    struct Data_: Decodable { let sessions: [Session]; let folds: [Fold]; let queries: [Query]; let filters: [String]; let parts: [Parts]; let searches: [Search]; let snippets: [Snippet] }

    static let page: Data_ = { try! JSONDecoder().decode(Data_.self, from: Data(FindParityData.json.utf8)) }()

    static func turn(_ e: Exchange) -> FindTurn {
        FindTurn(uid: e.uid, source: e.source ?? "", label: e.label ?? "", input: e.input ?? "", delivered: e.delivered ?? [], isRepeat: e.repeat ?? false, reply: e.reply ?? "", narration: e.narration ?? [],
                 steps: (e.steps ?? []).map { FindStep(summary: $0.s ?? "", path: $0.p ?? "", command: $0.c ?? "", failed: ($0.f ?? 0) != 0) },
                 verdict: e.verdict ?? "", askState: e.ask_state, at: e.at, replyAt: e.reply_at, folded: e.folded ?? false)
    }
    static let conversations: [FindConversation] = page.sessions.map { FindConversation(id: $0.id, turns: $0.exchanges.map(turn)) }
    static func conversation(_ id: String) -> FindConversation { conversations.first { $0.id == id }! }
    static func string(_ units: [UInt16]) -> String { String(decoding: units, as: UTF16.self) }

    // MARK: Against the page's answers

    @Test func foldingMatchesThePage() {
        for f in Self.page.folds { #expect(FindRules.fold(f.text) == f.folded, "\(f.text)") }
    }

    @Test func queriesParseAsThePageParsesThem() {
        for q in Self.page.queries {
            let p = FindRules.parse(q.query)
            #expect(p.terms == q.terms && p.ok == q.ok, "query \(q.query.debugDescription): \(p.terms) \(p.ok) against \(q.terms) \(q.ok)")
        }
    }

    @Test func theFiltersAreThePagesInThePagesOrder() {
        #expect(FindWho.allCases.map(\.rawValue) == Self.page.filters)
    }

    @Test func thePartsOfEveryConversationAreThePages() {
        for expected in Self.page.parts {
            let conv = Self.conversation(expected.conv)
            #expect(conv.fields.map(\.key) == expected.parts.map(\.key), "the parts of \(expected.conv)")
            for (f, e) in zip(conv.fields, expected.parts) {
                let turn = conv.turns[f.index]
                #expect(f.who == e.who && f.label == e.label && f.at == e.at && f.needs == e.needs && f.folded == e.folded, "\(e.key) names")
                #expect(FindRules.partText(turn, f.part) == e.text, "\(e.key) text")
                #expect(Self.string(f.low) == e.low, "\(e.key) low")
                #expect(Self.string(f.failedLow) == e.failedLow, "\(e.key) failed")
            }
        }
    }

    @Test func everySearchListsThePagesMatchesInThePagesOrder() {
        for s in Self.page.searches {
            let terms = FindRules.units(FindRules.parse(s.query).terms)
            let who = FindWho(rawValue: s.who)!
            let hits: [FindHit]
            if s.scope == "all" { hits = FindRules.search(Self.conversations, terms: terms, who: who) } else { hits = FindRules.search(Self.conversation(s.conv!), terms: terms, who: who) }
            let got = hits.map { "\($0.conv) \($0.key) \($0.count)" }, want = s.hits.map { "\($0.conv) \($0.key) \($0.count)" }
            #expect(got == want, "\(s.query.debugDescription) \(s.who) \(s.scope): \(got) against \(want)")
        }
    }

    @Test func everySnippetIsThePages() {
        #expect(!Self.page.snippets.isEmpty)
        for s in Self.page.snippets {
            let conv = Self.conversation(s.conv)
            let f = conv.fields.first { $0.key == s.key }!
            let got = FindRules.snippet(f, in: conv.turns[f.index], terms: FindRules.units(FindRules.parse(s.query).terms))
            #expect(got.pieces.map { "\($0.hit ? "[" : "")\($0.text)" } == s.pieces.map { "\($0.hit ? "[" : "")\($0.text)" }, "\(s.query) in \(s.key)")
            #expect(got.cutBefore == s.cut.before && got.cutAfter == s.cut.after, "\(s.query) in \(s.key) cuts")
        }
    }

    // MARK: The page's own cases (find.test.js)

    func turn(_ extra: (inout FindTurn) -> Void) -> FindTurn {
        var t = FindTurn(source: "captain", label: "You", verdict: "no-action", at: 100)
        extra(&t)
        return t
    }
    func hits(_ turns: [FindTurn], _ query: String, _ who: FindWho = .any) -> [String] {
        FindRules.search(FindConversation(id: "s1", turns: turns), terms: FindRules.units(FindRules.parse(query).terms), who: who).map(\.key)
    }

    @Test func notesAreMatchedAsThePageDrawsThem() {
        let t = turn { $0.input = "go"; $0.narration = ["Status: the **real** cause is in `import_catalog.py`, not the loader.", "Second message about a **bold that spans\ntwo lines** after."] }
        #expect(hits([t], "real cause") == ["n0:notes"])
        #expect(hits([t], "import_catalog.py") == ["n0:notes"])
        #expect(hits([t], "spans two lines") == ["n0:notes"])
        #expect(hits([t], "**").isEmpty)
    }

    @Test func foldingKeepsOneCharacterForOneCharacter() {
        for text in ["Plain TEXT", "It\u{2019}s \u{201C}quoted\u{201D} \u{2018}too\u{2019}", "a\u{2010}b\u{2011}c\u{2012}d\u{2013}e\u{2014}f\u{2015}g\u{2212}h", "dotted \u{0130}stanbul", "non\u{00A0}breaking", "astral \u{1D400} done"] {
            #expect(FindRules.fold(text).utf16.count == text.utf16.count, "\(text)")
        }
        #expect(FindRules.fold("It\u{2019}s \u{201C}Quoted\u{201D}") == "it's \"quoted\"")
        #expect(FindRules.fold("A\u{00A0}B") == "a b")
        #expect(FindRules.fold("\u{0130}x").utf16.count == 2)
    }

    @Test func aQueryIsWordsAndQuotedPhrases() {
        #expect(FindRules.parse("Merge Request").terms == ["merge", "request"])
        #expect(FindRules.parse("the \"exact   phrase\" here").terms == ["the", "exact phrase", "here"])
        #expect(FindRules.parse("say \"unclosed quote").terms == ["say", "unclosed quote"])
        #expect(FindRules.parse("a").ok == false)
        #expect(FindRules.parse("ab").ok)
        #expect(FindRules.parse("a b").ok)
        #expect(FindRules.parse("   ").terms.isEmpty)
        // A phrase with only quote marks has no words.
        #expect(FindRules.parse("\"\" \"\"").terms.isEmpty)
    }

    @Test func aReplyIsMatchedOnWhatThePageDraws() {
        let t = turn { $0.reply = "The **bold** `code` and a [label](https://example.com/x) and ~~struck~~ words, __under__.\n\n| h1 | h2 |\n|---|---|\n| c1 | c2 |" }
        let text = FindRules.partText(t, .reply)
        #expect(text.contains("bold code and a label https://example.com/x"))
        #expect(!text.contains("**") && !text.contains("|") && !text.contains("__"))
        #expect(text.contains("h1 h2 c1 c2"))
    }

    @Test func everyWordMustBeInOnePart() {
        let t = turn { $0.input = "alpha only"; $0.reply = "beta only" }
        #expect(hits([t], "alpha beta").isEmpty)
        #expect(hits([t], "alpha only") == ["n0:in"])
        #expect(hits([t], "beta alpha").isEmpty)
    }

    @Test func aDoorbellSearchesWhatItDeliveredAndARepeatIsNotSearchedAtAll() {
        let first = turn { $0.source = "firstmate"; $0.label = "Firstmate"; $0.input = "doorbell: read your inbox"; $0.delivered = ["Rebase onto main first."] }
        let again = turn { $0.source = "firstmate"; $0.label = "Firstmate"; $0.input = "doorbell: read your inbox"; $0.isRepeat = true }
        let wake = turn { $0.source = "wake"; $0.label = "watcher"; $0.input = "the watcher rang"; $0.reply = "Nothing new."; $0.folded = true }
        let divider = turn { $0.source = "session"; $0.input = "Session cleared" }
        let conv = FindConversation(id: "s", turns: [first, again, wake, divider])
        #expect(conv.fields.map(\.key) == ["n0:in", "n2:reply"])
        #expect(hits([first, again, wake, divider], "rebase", .firstmate) == ["n0:in"])
        #expect(hits([first, again, wake, divider], "doorbell").isEmpty)
        #expect(conv.fields[1].folded && conv.fields[1].label == "Wake-up reply")
    }

    @Test func theNeedsYouFilterFindsOnlyTheAsksStillOpen() {
        let open = turn { $0.reply = "which one?"; $0.verdict = "needs-you" }
        let settled = turn { $0.reply = "which one?"; $0.verdict = "needs-you"; $0.askState = "settled" }
        let none = turn { $0.reply = "which one?" }
        #expect(hits([open, settled, none], "which", .needs) == ["n0:reply"])
        #expect(hits([open, settled, none], "which", .replies).count == 3)
    }

    @Test func theToolsAndFailedFiltersReadStepsAlone() {
        let t = turn { $0.input = "loader ran"; $0.reply = "loader reply"; $0.steps = [FindStep(summary: "Run the import", path: "", command: "python3 import.py", failed: true), FindStep(summary: "Read the loader", path: "src/loader.py", command: "", failed: false)] }
        #expect(hits([t], "loader", .tools) == ["n0:steps"])
        #expect(hits([t], "loader", .failed).isEmpty)
        #expect(hits([t], "import.py", .failed) == ["n0:steps"])
        #expect(hits([t], "loader", .replies) == ["n0:reply"])
        #expect(hits([t], "loader").count == 3)
    }

    @Test func onlyTheStartOfACommandIsSearched() {
        let t = turn { $0.steps = [FindStep(summary: "Run", command: String(repeating: "x", count: 100) + " tailword", failed: false)] }
        #expect(hits([t], "tailword", .tools).isEmpty)
        #expect(hits([t], "xxxx", .tools) == ["n0:steps"])
    }

    @Test func allConversationsListTheNewestMatchFirst() {
        let a = FindConversation(id: "a", turns: [turn { $0.input = "word one"; $0.at = 10 }, turn { $0.input = "word two"; $0.at = 30 }])
        let b = FindConversation(id: "b", turns: [turn { $0.input = "word three"; $0.at = 20 }, turn { $0.input = "word four"; $0.at = 5 }])
        let all = FindRules.search([a, b], terms: FindRules.units(["word"]), who: .any).map { "\($0.conv):\($0.index)" }
        #expect(all == ["a:1", "a:0", "b:0", "b:1"])
        #expect(FindRules.search(a, terms: FindRules.units(["word"]), who: .any).map(\.index) == [0, 1])
    }

    @Test func theOccurrencesOfEveryWordAreCountedAndAWordIsNotCountedInsideItself() {
        let t = turn { $0.input = "aaaa aaaa and cat" }
        let low = Array(FindRules.fold(FindRules.partText(t, .input)).utf16)
        #expect(FindRules.occurrences(low, FindRules.units(["aa"])) == 4)
        #expect(FindRules.occurrences(low, FindRules.units(["aa", "cat"])) == 5)
    }

    @Test func aMatchKeepsItsNameWhenTurnsAboveItShift() {
        var named = turn { $0.uid = "t9"; $0.input = "findme" }
        #expect(hits([named], "findme") == ["t9:in"])
        named.uid = nil
        #expect(hits([turn { $0.input = "x" }, named], "findme") == ["n1:in"])
    }
}
