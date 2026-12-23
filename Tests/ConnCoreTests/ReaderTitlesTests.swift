import Testing
import Foundation
import ConnCore

@Suite("Reader titles and starred choices: what a Craft Anything build is called, and offering a starred session no agent runs") struct ReaderTitlesTests {
    func feed(_ json: String) -> Data { json.data(using: .utf8)! }

    let craft = #"{"id":"7d835d94-d2b2-4341-b4b8-9164508ec1c6","ids":["7d835d94-d2b2-4341-b4b8-9164508ec1c6"],"home":"craft-anything","where":"simple-gardenplan","title":"Craft Anything · simple-gardenplan","pane":null}"#
    let plain = #"{"id":"00000000-0000-4000-8000-000000000001","ids":["0a1d0000-0000-4000-8000-000000000001","00000000-0000-4000-8000-000000000001"],"pane":{"label":"fixture","live":true}}"#

    // MARK: the title in the glance feed

    @Test func aConversationsTitleIsKeptUnderItsIdAndUnderEveryIdOfItsChain() {
        let titles = ReaderTitles.parse(feed(#"{"version":1,"conversations":[{"id":"new-2","ids":["old-1","new-2"],"title":"Craft Anything · app"}]}"#))
        #expect(titles == ["old-1": "Craft Anything · app", "new-2": "Craft Anything · app"])
    }

    @Test func aConversationNoPaneNamesHasNoTitleAndKeepsItsName() {
        let titles = ReaderTitles.parse(feed(#"{"version":1,"conversations":[\#(plain),\#(craft)]}"#))
        #expect(titles == ["7d835d94-d2b2-4341-b4b8-9164508ec1c6": "Craft Anything · simple-gardenplan"])
    }

    @Test func aTitleIsOneTrimmedLineAndAnythingElseAddsNone() {
        let titles = ReaderTitles.parse(feed(#"{"conversations":[{"id":"a1","title":"  Craft\n Anything \t· x  "},{"id":"b2","title":""},{"id":"c3","title":"   "},{"id":"d4","title":5},{"id":"e5"},{"id":"has space","title":"no"},{"title":"no id"}]}"#))
        #expect(titles == ["a1": "Craft Anything · x"])
    }

    @Test func aLongTitleIsCutAndAFileThatIsNotAGlanceFeedGivesNone() {
        let long = String(repeating: "x", count: 400)
        let cut = ReaderTitles.parse(feed(#"{"conversations":[{"id":"a1","title":"\#(long)"}]}"#))["a1"]
        #expect(cut?.count == ReaderTitles.maxLength)
        #expect(cut?.hasSuffix("…") == true)
        #expect(ReaderTitles.parse(feed("not json")).isEmpty)
        #expect(ReaderTitles.parse(feed(#"{"version":1}"#)).isEmpty)
        #expect(ReaderTitles.parse(feed(#"[1,2]"#)).isEmpty)
    }

    // MARK: the name on a chip, a column and a switcher row

    @Test func theNameIsTheAgentThenTheRecordedPaneLabelThenTheTitleThenTheStartOfTheId() {
        let id = "7d835d94-d2b2-4341-b4b8-9164508ec1c6"
        let titles = [id: "Craft Anything · simple-gardenplan"]
        #expect(StarLabels.resolve(conv: id, agentNames: [:], recorded: [:], titles: titles) == "Craft Anything · simple-gardenplan")
        #expect(StarLabels.resolve(conv: id, agentNames: [:], recorded: [id: "pane label"], titles: titles) == "pane label")
        #expect(StarLabels.resolve(conv: id, agentNames: [id: "agent"], recorded: [id: "pane label"], titles: titles) == "agent")
        #expect(StarLabels.resolve(conv: id, agentNames: [:], recorded: [:], titles: [:]) == "7d835d94")
        #expect(StarLabels.resolve(conv: id, agentNames: [:], recorded: [:]) == "7d835d94", "a caller with no titles names it as it always did")
        #expect(StarLabels.resolve(conv: id, agentNames: [:], recorded: [:], titles: [id: ""]) == "7d835d94")
    }

    // MARK: the stars no agent runs

    @Test func onlyTheStarsNoAgentRunsAreOfferedInTheOrderOfTheRowWithTheirNames() {
        let order = ["a", "b", "c", "d"]
        let choices = StarredChoices.withoutAgent(order: order, hasAgent: { $0 == "b" || $0 == "d" }, label: { "name-\($0)" })
        #expect(choices == [StarredChoice(conv: "a", label: "name-a"), StarredChoice(conv: "c", label: "name-c")])
        #expect(choices.map(\.id) == ["a", "c"])
        #expect(StarredChoices.withoutAgent(order: order, hasAgent: { _ in true }, label: { $0 }).isEmpty)
        #expect(StarredChoices.withoutAgent(order: [], hasAgent: { _ in false }, label: { $0 }).isEmpty)
    }

    @Test func aSwitcherQueryKeepsTheChoicesWhoseNameHasIt() {
        let all = [StarredChoice(conv: "7d835d94-aaaa", label: "Craft Anything · simple-gardenplan"), StarredChoice(conv: "56c55fde-bbbb", label: "refund-webhook-retry")]
        #expect(StarredChoices.matching(all, query: "").count == 2)
        #expect(StarredChoices.matching(all, query: "   ").count == 2)
        #expect(StarredChoices.matching(all, query: "CRAFT").map(\.conv) == ["7d835d94-aaaa"])
        #expect(StarredChoices.matching(all, query: "garden").map(\.conv) == ["7d835d94-aaaa"])
        #expect(StarredChoices.matching(all, query: "webhook").map(\.conv) == ["56c55fde-bbbb"])
        #expect(StarredChoices.matching(all, query: "7d83").map(\.conv) == ["7d835d94-aaaa"], "the start of the id, as the chip shows it when nothing names it")
        #expect(StarredChoices.matching(all, query: "nothing").isEmpty)
    }

    @Test func theWordForTheGroupListsAllOfThemAndNoOtherWordDoes() {
        let all = [StarredChoice(conv: "a", label: "one"), StarredChoice(conv: "b", label: "two")]
        #expect(StarredChoices.matching(all, query: "starred").count == 2)
        #expect(StarredChoices.matching(all, query: "star").count == 2)
        #expect(StarredChoices.matching(all, query: "starredx").isEmpty)
    }
}
