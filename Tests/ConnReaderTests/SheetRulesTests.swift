import Testing
import Foundation
@testable import ConnReader

/// The answer sheet's rules (slice D4): every case of the page's `sheet.test.js`, the page's own rules run over its frozen fixtures, and the edges of the
/// parts of the page's script around the rules block (`clean`, the pointer, a card's dependencies).
@Suite("Answer sheet: the rules") struct SheetRulesTests {
    typealias R = SheetRules

    // MARK: sheet.test.js

    /// The questionnaire `build_questionnaire.parse_questionnaire` makes of the review in `sheet.test.js`: three cards, the recommended choice starred.
    static func review(b2Starred: Bool = true, sent: [String: String] = [:]) -> AnswerSheet {
        AnswerSheet(title: "Review group B", cards: [
            AnswerCard(key: "B1", question: "Which month the note covers", depends: "none", recommended: "The previous month.",
                       options: [SheetOption(value: "previous", recommended: true), SheetOption(value: "current"), SheetOption(value: "custom")]),
            AnswerCard(key: "B2", question: "Who receives the copy", depends: "B1", recommended: b2Starred ? "Send it to finance only." : "Send it to finance and ops.",
                       options: [SheetOption(value: "finance", recommended: b2Starred), SheetOption(value: "ops"), SheetOption(value: "both")]),
            AnswerCard(key: "B3", question: "How many rows the table may hold", depends: "none", recommended: "`500`",
                       options: [SheetOption(value: "100"), SheetOption(value: "500", recommended: true), SheetOption(value: "1000")]),
        ], session: "abcd1234-0000-4000-8000-000000000001", at: 1_796_000_000, sent: sent, sentAt: sent.isEmpty ? nil : 1)
    }

    func fill(_ q: AnswerSheet, _ a: R.Picks, reopened: Bool = false) -> [String] { R.fillPlan(q, a, reopened: reopened).map { "\($0.key)=\($0.value)" } }

    @Test func fillRecommendedFillsAllThreeOnTheLabReview() {
        #expect(fill(Self.review(), [:]) == ["B1=previous", "B2=finance", "B3=500"])
    }

    @Test func fillLeavesAloneACardAlreadyPickedAndACardWhoseRecommendationNamesNoSingleChoice() {
        let q = Self.review(b2Starred: false)
        #expect(R.fillPlan(q, ["B1": "current"], reopened: false).map(\.key) == ["B3"], "B1 picked; B2 names two choices, so none is starred")
    }

    @Test func thePreviewIsExactlyWhatSendTypesWithNoGapForACardLeftOut() {
        let q = Self.review()
        let pointer = "Re your reply at 09:14 (\"Review group B\"): "
        let picked = ["B3": "1000"]
        let typed = R.messageOf(q, picked, pointer: pointer, reopened: false)
        #expect(typed == pointer + "B3=1000" && !typed.contains("?"))
        #expect(R.leftOut(q, picked, reopened: false) == ["B1", "B2"])
        #expect(R.countText(q, picked, reopened: false) == "1 of 3 answered. B1 and B2 are left out of what Send types.")
        #expect(R.countText(q, ["B1": "a", "B2": "b", "B3": "c"], reopened: false) == "3 of 3 answered")
        #expect(R.countText(q, [:], reopened: false) == "0 of 3 answered")
        #expect(R.messageOf(q, [:], pointer: pointer, reopened: false) == "", "nothing picked, nothing to send")
    }

    @Test func aSheetTheSessionAlreadyAnsweredIsAnsweredAndSendsNothingUntilAnswerAgain() {
        let q = Self.review(sent: ["B1": "previous", "B2": "finance", "B3": "500"])
        #expect(R.isAnswered(q, reopened: false))
        #expect(R.openCards(q, reopened: false).isEmpty)
        #expect(R.messageOf(q, ["B1": "current"], pointer: "P: ", reopened: false) == "", "a draft is not sent over a sent answer")
        #expect(R.fillPlan(q, [:], reopened: false).isEmpty)
        #expect(!R.isAnswered(q, reopened: true), "reopened")
        #expect(R.openCards(q, reopened: true).count == 3)
        #expect(R.messageOf(q, ["B1": "current"], pointer: "P: ", reopened: true) == "P: B1=current")
    }

    @Test func aPartAnsweredSheetKeepsTheAnsweredCardsOutOfTheLineAndCountsOnlyTheOpenOnes() {
        let q = Self.review(sent: ["B1": "previous"])
        #expect(!R.isAnswered(q, reopened: false))
        #expect(R.settledKeys(q, reopened: false) == ["B1"])
        #expect(R.fillPlan(q, [:], reopened: false).map(\.key) == ["B2", "B3"])
        #expect(R.messageOf(q, ["B1": "current", "B2": "ops"], pointer: "P: ", reopened: false) == "P: B2=ops")
        #expect(R.countText(q, ["B2": "ops"], reopened: false) == "1 of 2 answered. B3 is left out of what Send types.")
    }

    // MARK: The line

    @Test func theLineIsInCardOrderWithTheCorrectionsAfterAndAnAnswerKeepsItsEqualsSigns() {
        var q = Self.review()
        q = AnswerSheet(cards: q.cards, corrections: ["A9"], session: q.session, at: q.at)
        // The picks are a dictionary, so the order can only come from the sheet's cards.
        let a = ["A9": "fix it", "B3": "k=v", "B1": "current"]
        #expect(R.answerLine(q, a, reopened: false) == "B1=current;B3=k=v;A9=fix it")
        #expect(R.fields(q).map(\.key) == ["B1", "B2", "B3", "A9"] && R.fields(q).last?.isCorrection == true)
        #expect(R.answerLine(q, ["B1": ""], reopened: false) == "", "an empty answer is no answer")
    }

    @Test func aCorrectionIsTypedEvenWhenTheCardsAreAllSent() {
        let q = AnswerSheet(cards: Self.review().cards, corrections: ["A9"], session: "s", at: 1, sent: ["B1": "a", "B2": "b", "B3": "c"])
        #expect(R.isAnswered(q, reopened: false))
        #expect(R.answerLine(q, ["A9": "later"], reopened: false) == "A9=later")
    }

    @Test func twoHundredCardsGiveOneLongLine() {
        let cards = (1...200).map { AnswerCard(key: "K\($0)", options: [SheetOption(value: "v\($0)", recommended: true)]) }
        let q = AnswerSheet(cards: cards, session: "s", at: 1)
        let plan = R.fillPlan(q, [:], reopened: false)
        #expect(plan.count == 200)
        var a = R.Picks(); for f in plan { a[f.key] = f.value }
        let line = R.answerLine(q, a, reopened: false)
        #expect(line.hasPrefix("K1=v1;K2=v2;") && line.hasSuffix(";K200=v200") && line.split(separator: ";").count == 200)
        #expect(R.countText(q, a, reopened: false) == "200 of 200 answered")
    }

    @Test func listKeysReadsLikeTheirList() {
        #expect(R.listKeys([]) == "" && R.listKeys(["A"]) == "A" && R.listKeys(["A", "B"]) == "A and B" && R.listKeys(["A", "B", "C"]) == "A, B and C" && R.listKeys(["A", "B", "C", "D"]) == "A, B, C and D")
    }

    // MARK: A pick

    @Test func cleanTurnsASemicolonOrALineBreakIntoACommaAndCollapsesWhiteSpace() {
        #expect(R.clean("a;b") == "a, b")
        #expect(R.clean("a ;  b") == "a , b")
        #expect(R.clean(";;;") == ",")
        #expect(R.clean("\n\nx\r\n") == ", x,")
        #expect(R.clean("first;\nsecond  third\r\n") == "first, second third,")
        #expect(R.clean("  \t padded \n ") == "padded ,")
        #expect(R.clean("   ") == "" && R.clean("") == "")
        #expect(R.clean("k=v") == "k=v", "an equals sign stays")
    }

    @Test func cleanUsesJavaScriptsWhiteSpaceNotTheOnesOfAnotherSystem() {
        #expect(R.clean("a\u{00A0}\u{00A0}b") == "a b", "a no-break space is white space")
        #expect(R.clean("\u{FEFF}x\u{FEFF}") == "x", "the byte order mark is trimmed, as JavaScript's trim does")
        #expect(R.clean("a\u{0B}b") == "a b", "the vertical tab is white space")
        #expect(R.clean("a\u{2028}b\u{3000}c") == "a b c")
        #expect(R.clean("a\u{200B}b") == "a\u{200B}b", "a zero-width space is not white space in JavaScript")
        #expect(R.clean("caf\u{00E9} \u{1F600}") == "caf\u{00E9} \u{1F600}")
    }

    // MARK: Around a card

    @Test func aCardNamesTheKeysItDependsOn() {
        func deps(_ s: String) -> [String] { R.dependencies(AnswerCard(key: "X", depends: s)) }
        #expect(deps("A1, B2") == ["A1", "B2"] && deps("none").isEmpty && deps("").isEmpty)
        #expect(deps("needs A1 and B12") == ["A1", "B12"] && deps("(A1)") == ["A1"] && deps("A1-B2") == ["A1", "B2"])
        #expect(deps("A123").isEmpty, "three digits are not a key")
        #expect(deps("xA1").isEmpty && deps("A1_").isEmpty && deps("a1").isEmpty && deps("A").isEmpty)
        #expect(deps("A1A2").isEmpty, "a key runs into a word")
    }

    @Test func aDependencyIsMissingUntilItIsPickedOrSent() {
        let card = AnswerCard(key: "B2", depends: "A1, B1")
        #expect(R.missingDependencies(card, picks: [:], sent: [:]) == ["A1", "B1"])
        #expect(R.missingDependencies(card, picks: ["A1": "x"], sent: [:]) == ["B1"])
        #expect(R.missingDependencies(card, picks: ["A1": "x"], sent: ["B1": "y"]).isEmpty)
        #expect(R.missingDependencies(card, picks: ["A1": ""], sent: [:]) == ["A1", "B1"], "an empty pick is not an answer")
    }

    // MARK: The pointer

    static let utc = TimeZone(identifier: "UTC")!
    static func time(_ at: Double) -> String { BarPointer.time(at, timeZone: utc) }

    @Test func theLineStartsWithAPointerToTheReplyThatAsked() {
        var q = Self.review()
        q = AnswerSheet(title: q.title, cards: q.cards, session: q.session, at: q.at, reply: "## Review group B\n\nThree calls.")
        let want = "Re your reply at \(Self.time(q.at)) (\"Review group B\"): "
        #expect(R.pointer(q, now: Date(timeIntervalSince1970: q.at + 60), timeZone: Self.utc) == want)
    }

    @Test func aSheetFromBeforeAClearNamesTheLogAndGivesTheQuestions() {
        let q = AnswerSheet(cards: Self.review().cards, session: "abcd1234-0000", at: 1_796_000_000, reply: "Review group B\n\nBody.", fromSession: "ffff0000-1111-2222", log: "/tmp/example/old.jsonl")
        let p = R.pointer(q, now: Date(timeIntervalSince1970: q.at + 60), timeZone: Self.utc)
        #expect(p == "[From session ffff0000, before a /clear; its log: /tmp/example/old.jsonl] Re your reply at \(Self.time(q.at)) (\"Review group B\"), which asked: \"B1: Which month the note covers / B2: Who receives the copy / B3: How many rows the table may hold\": ")
    }

    @Test func aSheetFromBeforeACompactionNamesTheLogToo() {
        let q = AnswerSheet(cards: [AnswerCard(key: "A1", question: "Keep it?")], session: "abcd1234", at: 1_796_000_000, reply: "Plain words", log: "/tmp/example/old.jsonl", compactedAway: true)
        let p = R.pointer(q, now: Date(timeIntervalSince1970: q.at + 60), timeZone: Self.utc)
        #expect(p == "[From before this session's last compaction; its log: /tmp/example/old.jsonl] Re your reply at \(Self.time(q.at)) (\"Plain words\"), which asked: \"A1: Keep it?\": ")
    }

    @Test func aClearedSheetWithNoCardsFallsBackToTheFirstWordsOfTheReply() {
        let q = AnswerSheet(session: "abcd1234", at: 0, reply: "## Heading\n\nSome *words* here.", fromSession: "ffff0000", log: "/tmp/example/old.jsonl")
        #expect(R.pointer(q, now: Date(), timeZone: Self.utc) == "[From session ffff0000, before a /clear; its log: /tmp/example/old.jsonl] Re your reply, which began: \"Heading Some words here.\": ")
    }

    // MARK: The page's own rules over the frozen fixtures

    struct Scenario: Decodable {
        let name: String
        let picks: [String: String]
        let reopened: Bool
        let sent: [String: String]
        let line: String
        let count: String
        let leftOut: [String]
        let fill: [String]
        let open: [String]
        let answered: Bool
    }

    struct PointerCase: Decodable {
        let name: String
        let at: Double
        let reply: String
        let unheld: Bool
        let asks: [String]
        let now: Double
        let text: String
    }

    struct Parity: Decodable {
        let fixtures: [String: [Scenario]]
        let pointers: [PointerCase]
    }

    static var fixtureDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("setup/transcript-reader/answer-sheet-fixtures")
    }

    /// A fixture's expected cards as the sheet holds them (`.expect.json`: options are `[value, note, recommended]`).
    static func cards(of expect: [String: Any]) -> [AnswerCard] {
        ((expect["cards"] as? [[String: Any]]) ?? []).map { c in
            let options = ((c["options"] as? [[Any]]) ?? []).map { o in SheetOption(value: o[0] as? String ?? "", note: o[1] as? String ?? "", recommended: o[2] as? Bool ?? false) }
            return AnswerCard(key: c["key"] as? String ?? "", question: c["question"] as? String ?? "", depends: c["depends"] as? String ?? "", recommended: c["recommended"] as? String ?? "", options: options)
        }
    }

    @Test func theStartOfTheLineEqualsWhatThePagesOwnPointerWritesForTheSameReply() throws {
        let cases = try JSONDecoder().decode(Parity.self, from: Data(SheetParityData.json.utf8)).pointers
        #expect(cases.count >= 15)
        for c in cases {
            let got = BarPointer.reply(at: c.at, reply: c.reply, unheld: c.unheld, asks: c.asks, now: Date(timeIntervalSince1970: c.now), timeZone: Self.utc)
            #expect(got == c.text, "\(c.name)")
        }
    }

    @Test func theLineAndTheCountEqualThePagesForEveryFrozenFixture() throws {
        let expected = try JSONDecoder().decode(Parity.self, from: Data(SheetParityData.json.utf8)).fixtures
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.fixtureDir.path).filter { $0.hasSuffix(".expect.json") }.sorted()
        #expect(!files.isEmpty, "the frozen fixtures are in the repository")
        var checked: [String] = []
        let pointer = "Re your reply at 09:14 (\"Review\"): "
        for file in files {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixtureDir.appendingPathComponent(file))) as? [String: Any] ?? [:]
            guard json["sheet"] as? Bool == true else { continue }
            let name = String(file.dropLast(".expect.json".count))
            let scenarios = try #require(expected[name], "SheetParityData has no \(name): regenerate it with the page's rules")
            let cards = Self.cards(of: json)
            #expect(!cards.isEmpty)
            for s in scenarios {
                let q = AnswerSheet(cards: cards, leftOut: json["left_out"] as? [String] ?? [], session: "abcd1234", at: 1, sent: s.sent, sentAt: s.sent.isEmpty ? nil : 1)
                let who = "\(name) / \(s.name)"
                #expect(R.messageOf(q, s.picks, pointer: pointer, reopened: s.reopened) == s.line, "\(who): the line")
                #expect(R.countText(q, s.picks, reopened: s.reopened) == s.count, "\(who): the count")
                #expect(R.leftOut(q, s.picks, reopened: s.reopened) == s.leftOut, "\(who): what the line leaves out")
                #expect(R.fillPlan(q, s.picks, reopened: s.reopened).map { "\($0.key)=\($0.value)" } == s.fill, "\(who): Fill recommended")
                #expect(R.openCards(q, reopened: s.reopened).map(\.key) == s.open, "\(who): the open cards")
                #expect(R.isAnswered(q, reopened: s.reopened) == s.answered, "\(who): answered")
            }
            // The custom picks the page cleaned are what `clean` gives here.
            if let custom = scenarios.first(where: { $0.name == "custom" }), let first = cards.first, cards.count > 1 {
                #expect(custom.picks[first.key] == R.clean("first;\nsecond  third\r\n") && custom.picks[cards[1].key] == R.clean("k=v; w"), "\(name): clean")
            }
            checked.append(name)
        }
        #expect(checked.sorted() == expected.keys.sorted(), "every fixture that makes a sheet is in SheetParityData, and no more")
        #expect(checked.count >= 4)
    }
}
