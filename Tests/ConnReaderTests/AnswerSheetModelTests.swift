import Testing
import Foundation
@testable import ConnReader

/// What the tests of the sheet's model share: made-up questionnaires written into a folder in the reader's layout, a stand-in host with a bar whose sender
/// records and sends nothing, and a model on top. No pane, no reader route and no network is ever reached.
@MainActor enum SheetEnv {
    static let conv = "aaaaaaaa-0000-4000-8000-0000000000d4"
    static let at = 1_796_000_000.0
    static let sheetID = "aaaaaaaa:1796000000"

    static func card(_ key: String, _ question: String = "A question", options: [(String, Bool)]? = nil, depends: String = "none", recommended: String = "") -> [String: Any] {
        let opts = options ?? [("a", true), ("b", false)]
        return ["key": key, "question": question, "depends": depends, "recommended": recommended,
                "options": opts.map { ["value": $0.0, "note": "", "recommended": $0.1] as [String: Any] }]
    }

    static func sheet(at: Double = at, cards: [[String: Any]]? = nil, sent: [String: String] = [:], corrections: [String] = [], title: String = "Review", extra: [String: Any] = [:]) -> [String: Any] {
        var q: [String: Any] = ["title": title, "intro": "The review.", "cards": cards ?? [card("A1", "Which month", recommended: "a"), card("A2", "Who gets it", options: [("x", false), ("y", false)]), card("A3", "How many", options: [("1", false), ("2", false)])],
                                "groups": [], "resolved": [], "locked": [], "corrections": corrections, "left_out": [], "reply_line": "Reply with keyed answers: A1=...",
                                "session": conv, "at": at, "reply": "## Review\n\nThree calls.", "sent": sent]
        if !sent.isEmpty { q["sent_at"] = at + 300 }
        for (k, v) in extra { q[k] = v }
        return q
    }

    static func folder(_ sheets: [[String: Any]], id: String = conv) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-sheet-\(UUID().uuidString)")
        try write(sheets, to: dir, id: id)
        return dir
    }

    static func write(_ sheets: [[String: Any]], to dir: URL, id: String = conv) throws {
        try FakeReaderData.write([.init(id: id, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: id, turns: 2, seed: 5), answerSheets: sheets)], to: dir)
    }

    @MainActor final class Host: AnswerSheetHost {
        var source: ReaderSource
        var bar: MessageBarModel?
        var entry: LiveIndex.Entry?
        var copied: [String] = []
        init(source: ReaderSource, bar: MessageBarModel?, entry: LiveIndex.Entry?) { self.source = source; self.bar = bar; self.entry = entry }
        var sheetSource: ReaderSource { source }
        var sheetBar: MessageBarModel? { bar }
        var sheetEntry: LiveIndex.Entry? { entry }
        func copyToPasteboard(_ text: String) { copied.append(text) }
    }

    @MainActor struct Setup {
        let model: AnswerSheetModel
        let host: Host
        let clock: ManualClock
        let folder: URL
        let storage: MemoryDraftStorage
        var sender: FixtureSender? { host.bar?.sender as? FixtureSender }
        var bar: MessageBarModel? { host.bar }
    }

    static func make(_ sheets: [[String: Any]]? = nil, sender: ReaderSending? = FixtureSender(), gate: SendGate = OpenSendGate(), withBar: Bool = true, open: String? = sheetID) async throws -> Setup {
        let dir = try folder(sheets ?? [sheet()])
        let source = FolderReaderSource(folder: dir)
        let entry = try await source.index().entry(forSession: conv)
        let clock = ManualClock()
        let bar: MessageBarModel? = withBar ? MessageBarModel(clock: clock, drafts: DraftStore(storage: MemoryDraftStorage(), now: { clock.time }), sender: sender, gate: gate) : nil
        let host = Host(source: source, bar: bar, entry: entry)
        let storage = MemoryDraftStorage()
        let model = AnswerSheetModel(storage: storage, now: { clock.time })
        model.host = host
        if let open { model.open(open); await model.opened() }
        return Setup(model: model, host: host, clock: clock, folder: dir, storage: storage)
    }

    static func settle(_ model: AnswerSheetModel, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain({ !model.isSending }, sourceLocation: sourceLocation)
    }

    struct Blocked: SendGate {
        func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
    }
}

@MainActor @Suite("Answer sheet: the model", .serialized) struct AnswerSheetModelTests {
    typealias E = SheetEnv

    // MARK: Opening

    @Test func aClickOpensTheSheetWithThatIdFromTheConversationsObject() async throws {
        let s = try await E.make()
        #expect(s.model.phase == .ready && s.model.isOpen && s.model.openID == E.sheetID)
        #expect(s.model.current?.cards.map(\.key) == ["A1", "A2", "A3"] && s.model.sheets.count == 1)
        #expect(s.model.message.isEmpty && s.model.countText == "0 of 3 answered")
    }

    @Test func aSheetThatIsNotInTheConversationIsANoticeNotACrash() async throws {
        let s = try await E.make(open: "aaaaaaaa:1")
        #expect(s.model.phase == .missing("This answer sheet is not in its conversation's copy any more.") && s.model.current == nil)
        s.model.close()
        #expect(s.model.phase == .closed && !s.model.isOpen)
    }

    @Test func aConversationWithNoSheetsHasANotice() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-sheet-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: E.conv, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: E.conv, turns: 2, seed: 5))], to: dir)
        let source = FolderReaderSource(folder: dir)
        let host = E.Host(source: source, bar: nil, entry: try await source.index().entry(forSession: E.conv))
        let model = AnswerSheetModel(); model.host = host
        model.open(E.sheetID); await model.opened()
        #expect(model.phase == .missing("This conversation has no answer sheet: no reply of it asks for keyed answers."))
    }

    @Test func anObjectThatCannotBeReadIsFailedAndTheNextRebuildTriesAgain() async throws {
        let s = try await E.make(open: nil)
        try Data("not json".utf8).write(to: s.folder.appendingPathComponent("a/\(E.conv).json"))
        s.model.open(E.sheetID); await s.model.opened()
        guard case .failed(let why) = s.model.phase else { Issue.record("phase \(s.model.phase)"); return }
        #expect(why.hasPrefix("The answer sheet could not be read"))
        try E.write([E.sheet()], to: s.folder)
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index()); await s.model.opened()
        #expect(s.model.phase == .ready && s.model.current != nil)
    }

    @Test func theSheetsAreListedNewestFirstAndSelectOpensAnother() async throws {
        let older = E.sheet(at: E.at - 3600, title: "Older", extra: ["session": E.conv])
        let s = try await E.make([older, E.sheet()])
        #expect(s.model.sheets.map(\.title) == ["Review", "Older"])
        s.model.pick("A1", "a")
        s.model.select("aaaaaaaa:\(Int(E.at) - 3600)")
        #expect(s.model.current?.title == "Older" && s.model.picks.isEmpty, "each sheet has its own picks")
        s.model.select(E.sheetID)
        #expect(s.model.picks == ["A1": "a"])
        #expect(s.model.choiceLabel(s.model.sheets[0]).hasSuffix("3 open") && s.model.choiceLabel(s.model.sheets[0]).hasPrefix("Atlas"))
    }

    @Test func anotherSheetOfTheSameConversationOpensWithoutReadingTheObjectAgainWhileTheStampIsTheSame() async throws {
        let s = try await E.make([E.sheet(), E.sheet(at: E.at - 60, title: "Other")])
        try Data("not json".utf8).write(to: s.folder.appendingPathComponent("a/\(E.conv).json"))
        s.model.open("aaaaaaaa:\(Int(E.at) - 60)")
        #expect(s.model.phase == .ready && s.model.current?.title == "Other", "nothing was read: the unreadable file is not met")
    }

    // MARK: Picking

    @Test func fillRecommendedPicksTheRecommendedChoiceOfEachOpenCardWithNone() async throws {
        let s = try await E.make([E.sheet(cards: [E.card("A1"), E.card("A2", options: [("x", false), ("y", false)]), E.card("A3", options: [("p", false), ("q", true)])])])
        s.model.pick("A3", "p")
        #expect(s.model.fillKeys == ["A1"] && s.model.fillHelp == "Fill A1 with the recommended choice")
        s.model.fill()
        #expect(s.model.picks == ["A1": "a", "A3": "p"], "A2 names none, and A3 was picked already")
        #expect(s.model.fillKeys.isEmpty && s.model.fillHelp == "No open card with a recommended choice is left to fill")
    }

    @Test func aPickTogglesOffWhenPickedAgainAndAnOtherOneReplacesIt() async throws {
        let s = try await E.make()
        s.model.pick("A1", "a")
        #expect(s.model.shown(s.model.current!.cards[0]) == "a" && s.model.isAnswered(s.model.current!.cards[0]))
        s.model.pick("A1", "b"); #expect(s.model.picks == ["A1": "b"])
        s.model.pick("A1", "b"); #expect(s.model.picks.isEmpty)
    }

    @Test func writeMyOwnKeepsWhatIsTypedWhileThePickIsTheCleanedCopy() async throws {
        let s = try await E.make()
        let card = s.model.current!.cards[0]
        s.model.openOwn("A1")
        #expect(s.model.ownBoxOpen(card) && s.model.picks.isEmpty, "an empty box is open and picks nothing")
        s.model.setOwn("A1", "first;\nsecond  third ")
        #expect(s.model.picks["A1"] == "first, second third" && s.model.ownText(card) == "first;\nsecond  third ")
        s.model.setOwn("A1", "a")
        #expect(s.model.ownBoxOpen(card) && s.model.shown(card) == "a" && !s.model.isCustom(card), "a typed value that equals a choice does not close its box")
        s.model.setOwn("A1", "  ;; ")
        #expect(s.model.picks["A1"] == ",", "a semicolon is words once cleaned, as the page keeps it")
        s.model.setOwn("A1", "   ")
        #expect(s.model.picks.isEmpty)
        s.model.pick("A1", "b")
        #expect(!s.model.ownBoxOpen(card) && s.model.ownText(card) == "b")
    }

    @Test func clearTakesEveryPickBackAndFillTakesTheOwnBoxesBackToo() async throws {
        let s = try await E.make([E.sheet(corrections: ["A9"])])
        s.model.pick("A1", "a"); s.model.setOwn("A2", "mine"); s.model.setOwn("A9", "fix")
        #expect(s.model.answers == "A1=a;A2=mine;A9=fix")
        s.model.clear()
        #expect(s.model.picks.isEmpty && s.model.answers.isEmpty && s.model.message.isEmpty)
        s.model.openOwn("A1")
        s.model.fill()
        #expect(s.model.picks == ["A1": "a"] && !s.model.ownBoxOpen(s.model.current!.cards[0]))
    }

    @Test func aCardsDependenciesShowUntilTheyAreAnswered() async throws {
        let s = try await E.make([E.sheet(cards: [E.card("A1"), E.card("A2", depends: "A1")])])
        let b = s.model.current!.cards[1]
        #expect(s.model.missingDependencies(b) == ["A1"])
        s.model.pick("A1", "a")
        #expect(s.model.missingDependencies(b).isEmpty)
    }

    // MARK: Draft

    @Test func theDraftSurvivesClosingTheSheetAndANewModel() async throws {
        let s = try await E.make()
        s.model.pick("A1", "a"); s.model.setOwn("A3", "five; or six")
        s.model.close()
        #expect(s.model.picksStore.draft("tr-q:\(E.conv):1796000000") != nil)
        #expect(s.bar?.drafts.draft("tr-q:\(E.conv):1796000000") == nil && s.bar?.drafts.draft("sheet:tr-q:\(E.conv):1796000000") == nil, "the bar's drafts are not touched")
        let again = AnswerSheetModel(storage: s.storage, now: { s.clock.time }); again.host = s.host
        again.open(E.sheetID); await again.opened()
        #expect(again.picks == ["A1": "a", "A3": "five, or six"])
        again.clear()
        #expect(again.picksStore.draft("tr-q:\(E.conv):1796000000") == nil, "nothing picked keeps no draft")
    }

    @Test func aReaderWithNoBarKeepsTheDraftInMemoryForTheModel() async throws {
        let s = try await E.make(withBar: false)
        s.model.pick("A1", "a")
        s.model.close(); s.model.open(E.sheetID); await s.model.opened()
        #expect(s.model.picks == ["A1": "a"])
    }

    @Test func aRebuildOfTheOpenSheetKeepsThePicksAndTheBoxes() async throws {
        let s = try await E.make()
        s.model.pick("A1", "b"); s.model.setOwn("A2", "typed ")
        try E.write([E.sheet(title: "Review, rebuilt")], to: s.folder)
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index()); await s.model.opened()
        #expect(s.model.current?.title == "Review, rebuilt" && s.model.picks == ["A1": "b", "A2": "typed"] && s.model.ownText(s.model.current!.cards[1]) == "typed ")
    }

    @Test func aRebuildThatTakesTheSheetAwayIsANotice() async throws {
        let s = try await E.make([E.sheet(), E.sheet(at: E.at - 60, title: "Other")])
        try E.write([E.sheet(at: E.at - 60, title: "Other")], to: s.folder)
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index()); await s.model.opened()
        #expect(s.model.phase == .missing("This answer sheet is not in its conversation's copy any more.") && s.model.current == nil)
    }

    // MARK: What the session already holds

    @Test func anAnsweredCardIsLockedAndAnswerAgainOpensIt() async throws {
        let s = try await E.make([E.sheet(sent: ["A1": "b"])])
        let a1 = s.model.current!.cards[0]
        #expect(s.model.isSent(a1) && s.model.shown(a1) == "b" && s.model.banner?.text.hasPrefix("Part answered") == true && s.model.banner?.line == "A1=b" && s.model.banner?.canReopen == true)
        s.model.pick("A1", "a"); s.model.setOwn("A1", "mine")
        #expect(s.model.picks.isEmpty, "a card the session answered cannot be changed")
        s.model.pick("A2", "x")
        #expect(s.model.answers == "A2=x" && s.model.countText == "1 of 2 answered. A3 is left out of what Send types.")
        s.model.answerAgain()
        #expect(!s.model.isSent(a1) && s.model.banner?.text.hasPrefix("You answered this") == true && s.model.banner?.canReopen == false)
        s.model.pick("A1", "a")
        #expect(s.model.answers == "A1=a;A2=x" && s.model.openCards.count == 3)
    }

    @Test func aSheetWithEveryCardAnsweredIsFinishedAndSendsNothingUntilAnswerAgain() async throws {
        let s = try await E.make([E.sheet(sent: ["A1": "a", "A2": "x", "A3": "a"], corrections: ["A9"])])
        #expect(s.model.isFinished && !s.model.canSend && s.model.banner?.text.hasPrefix("Answered") == true)
        s.model.setOwn("A9", "late")
        #expect(s.model.picks.isEmpty, "a correction is not changeable once every card is answered")
        #expect(s.model.corrections.isEmpty, "a correction that was not sent is not shown then")
        s.model.answerAgain()
        #expect(!s.model.isFinished && s.model.openCards.count == 3)
        s.model.setOwn("A9", "late")
        #expect(s.model.answers == "A9=late" && s.model.corrections.map(\.key) == ["A9"])
    }

    @Test func aSentCorrectionShowsReadOnlyWhenEveryCardIsAnswered() async throws {
        var q = E.sheet(sent: ["A1": "a", "A2": "x", "A3": "a", "A9": "fixed"], corrections: ["A9"])
        q["resolved"] = [["key": "A9", "submitted": "ok", "decision": "Read as ok"]]
        let s = try await E.make([q])
        let c = try #require(s.model.corrections.first)
        #expect(c.key == "A9" && c.readOnly && s.model.correctionValue("A9") == "fixed" && c.resolved?.decision == "Read as ok")
    }

    // MARK: Sending

    @Test func sendTypesExactlyThePointerAndTheLineToTheSheetsSession() async throws {
        let s = try await E.make()
        s.model.fill(); s.model.pick("A2", "y")
        let want = SheetRules.pointer(s.model.current!, now: Date(timeIntervalSince1970: s.clock.time)) + "A1=a;A2=y"
        #expect(s.model.message == want && s.model.pointer.hasPrefix("Re your reply at ") && s.model.canSend)
        s.model.send()
        try await E.settle(s.model)
        #expect(await s.sender?.calls == [FixtureSender.Call(session: E.conv, text: want, images: [])])
        #expect(s.model.result == AnswerSheetModel.Notice(ok: true, text: "Sent to fixture agent at \(BarPointer.time(s.clock.time)).") && s.model.sendLabel == "Sent")
        #expect(s.model.picks == ["A1": "a", "A2": "y"], "what was sent stays picked, as the page keeps it")
    }

    @Test func theSameTextIsNeverSentTwiceAndAChangedPickTurnsSendBackOn() async throws {
        let s = try await E.make()
        s.model.fill()
        s.model.send(); try await E.settle(s.model)
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.count == 1 && !s.model.canSend && s.model.sentRecord?.word == "Sent")
        #expect(s.model.why?.text.hasSuffix("Change an answer to send again.") == false, "the result of the send shows first")
        s.model.dismissResult()
        #expect(s.model.why?.text == "Sent at \(BarPointer.time(s.clock.time)). Change an answer to send again." && s.model.why?.bad == false)
        s.model.pick("A2", "x")
        #expect(s.model.canSend)
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.count == 2)
        // Going back to the first picks is a different send from the last one, so it goes.
        s.model.pick("A2", "x")
        #expect(s.model.canSend)
    }

    @Test func twoTapsBeforeTheAnswerSendOnce() async throws {
        let s = try await E.make()
        s.model.fill()
        s.model.send(); s.model.send()
        #expect(s.model.isSending && !s.model.canSend && s.model.sendLabel == "Sending\u{2026}")
        try await E.settle(s.model)
        #expect(await s.sender?.calls.count == 1)
    }

    @Test func theResultOfAGoodSendClearsAfterSixSeconds() async throws {
        let s = try await E.make()
        s.model.fill(); s.model.send(); try await E.settle(s.model)
        #expect(s.model.result?.ok == true)
        s.clock.advance(5.9); #expect(s.model.result != nil)
        s.clock.advance(0.2); #expect(s.model.result == nil)
    }

    @Test func aBlockedAgentTurnsSendOffInThePagesWordsAndCopyStillWorks() async throws {
        let s = try await E.make(gate: E.Blocked())
        s.model.fill()
        let why = "Atlas is waiting at a permission prompt or question. Answer it in Herdr first."
        #expect(s.model.sendReason == why && s.model.why?.text == why && !s.model.canSend)
        // The same gate under the message bar, which its page words apart from the sheet.
        s.bar?.setConversation(s.host.entry)
        #expect(s.bar?.disabledReason == "Atlas is at a permission prompt or question. Answer it in Herdr first.")
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.isEmpty == true)
        s.model.copy()
        #expect(s.host.copied == [s.model.message] && s.model.copied == true)
        s.clock.advance(1.6); #expect(s.model.copied == nil)
    }

    @Test func withWritesOffTheSheetReadsAndCopiesButCannotSend() async throws {
        let s = try await E.make(sender: nil)
        s.model.fill()
        #expect(s.model.sendReason == WritesWords.controlOff && !s.model.canSend)
        s.model.send()
        s.model.copy()
        #expect(s.host.copied.count == 1 && s.model.phase == .ready)
    }

    @Test func aReaderWithNoBarCannotSendEither() async throws {
        let s = try await E.make(withBar: false)
        s.model.fill(); s.model.send(); s.model.copy()
        #expect(s.model.sendReason == "This reader has no way to send, so Send is off. Copy still works." && !s.model.canSend && s.host.copied.count == 1)
    }

    @Test func aMessageFromTheBarStillBeingSentHoldsTheSheetBack() async throws {
        let s = try await E.make()
        s.model.fill()
        let bar = try #require(s.bar)
        bar.setConversation(s.host.entry)
        bar.text = "hi"; bar.press(); s.clock.advance(5)
        #expect(bar.flight && s.model.sendReason == "Another message is still being sent." && !s.model.canSend)
        try await BarFixtures.settle(bar)
        #expect(s.model.sendReason == nil)
    }

    @Test func aFailedSendKeepsThePicksAndTurnsSendBackOn() async throws {
        let s = try await E.make(sender: FixtureSender { _ in .notSent("Not sent: the reader could not be reached.") })
        s.model.fill()
        s.model.send(); try await E.settle(s.model)
        #expect(s.model.picks == ["A1": "a"] && s.model.canSend && s.model.result == AnswerSheetModel.Notice(ok: false, text: "Not sent: the reader could not be reached.") && s.model.sentRecord == nil)
        #expect(s.model.why?.bad == true)
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.count == 2, "the same answers can be tried again at once")
    }

    @Test func theReadersOwnRefusalIsShownInItsWords() async throws {
        let s = try await E.make(sender: FixtureSender { _ in .refused(code: "agent_blocked", message: SendRefusal.words(code: "agent_blocked", message: "")) })
        s.model.fill(); s.model.send(); try await E.settle(s.model)
        #expect(s.model.result?.text == "The agent is waiting at a permission prompt or question, so nothing was sent. Answer it in Herdr first." && s.model.canSend)
    }

    @Test func aLineTheReaderDidNotDeliverIsAFailureToo() async throws {
        let s = try await E.make(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", agent: "idle", delivery: .notDelivered)) })
        s.model.fill(); s.model.send(); try await E.settle(s.model)
        #expect(s.model.result?.ok == false && s.model.result?.text.hasPrefix("Atlas did not take those answers.") == true && s.model.canSend && s.model.picks == ["A1": "a"])
    }

    @Test func aSendWithNoAnswerIsNamedAndKeepsSendOffForExactlyThatText() async throws {
        let s = try await E.make(sender: FixtureSender { _ in .mayHaveRun("No answer from the reader (it took too long). It may have been done: check before trying again.") })
        s.model.fill(); s.model.send(); try await E.settle(s.model)
        #expect(s.model.result == AnswerSheetModel.Notice(ok: false, text: "No answer from the reader (it took too long). It may have been done: check before trying again."))
        #expect(s.model.picks == ["A1": "a"] && !s.model.canSend && s.model.sentRecord?.word == "May have gone" && s.model.sendLabel == "May have gone")
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.count == 1, "never sent again by a second tap")
        s.model.dismissResult()
        #expect(s.model.why?.text.contains("Check the pane; change an answer to send again.") == true)
        s.model.pick("A2", "x")
        #expect(s.model.canSend, "a changed answer is another line")
    }

    @Test func aLineOverFourThousandCharactersSendsNothingAndSaysSo() async throws {
        let s = try await E.make()
        s.model.setOwn("A1", String(repeating: "a", count: 4001))
        #expect(s.model.canSend)
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.isEmpty == true && s.model.result == AnswerSheetModel.Notice(ok: false, text: "The message is over 4000 characters.") && !s.model.isSending)
    }

    @Test func aSheetFromBeforeAClearTypesThePointerThatNamesItsLog() async throws {
        let s = try await E.make([E.sheet(extra: ["from_session": "ffff0000-0000-4000-8000-000000000009", "log": "/tmp/example/old.jsonl"])])
        s.model.fill()
        #expect(s.model.message.hasPrefix("[From session ffff0000, before a /clear; its log: /tmp/example/old.jsonl] Re your reply at ") && s.model.message.contains("which asked: \"A1: Which month / A2: Who gets it / A3: How many\": A1=a"))
    }

    @Test func twoHundredCardsFillAndSendInOneLine() async throws {
        let cards = (1...200).map { E.card("K\($0)", "Question \($0)", options: [("value-number-\($0)", true), ("w", false)]) }
        let s = try await E.make([E.sheet(cards: cards)])
        s.model.fill()
        #expect(s.model.picks.count == 200 && s.model.countText == "200 of 200 answered" && s.model.answers.hasSuffix(";K200=value-number-200"))
        #expect(s.model.message.utf16.count > SendRules.maxLength, "the line is longer than the route takes")
        s.model.send(); try await E.settle(s.model)
        #expect(await s.sender?.calls.isEmpty == true && s.model.result?.text == "The message is over 4000 characters.")
    }

    // MARK: The sheet follows the reader

    @Test func closingTheSheetKeepsWhatASendRecordedForTheNextTimeItOpens() async throws {
        let s = try await E.make()
        s.model.fill(); s.model.send(); try await E.settle(s.model)
        s.model.close()
        s.model.open(E.sheetID); await s.model.opened()
        #expect(s.model.sentRecord?.word == "Sent" && !s.model.canSend, "reopening the sheet does not offer the same line again")
    }

    @Test func theOriginalReplyPanelIsStateTheViewReads() async throws {
        let s = try await E.make()
        #expect(!s.model.replyOpen && s.model.current?.reply == "## Review\n\nThree calls.")
        s.model.replyOpen = true
        s.model.close()
        #expect(!s.model.replyOpen, "a closed sheet is closed whole")
    }
    // MARK: What the review of this slice found

    @Test func theDocksSendFollowsTheBarsSenderItsGateAndItsRequest() async throws {
        let s = try await E.make()
        s.model.fill()
        let bar = try #require(s.bar)
        bar.setConversation(s.host.entry)   // the bar is on this conversation, as in the app
        var changes = 0
        let watch = s.model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        bar.sender = nil
        #expect(changes >= 1 && !s.model.canSend, "writes turned off while the sheet is open: the sheet is drawn again")
        let afterSender = changes
        bar.sender = FixtureSender()
        #expect(changes > afterSender && s.model.canSend)
        let afterOn = changes
        bar.gate = E.Blocked()
        #expect(changes > afterOn && !s.model.canSend, "the gate refuses: the sheet is drawn again")
        bar.gate = OpenSendGate()
        let afterGate = changes
        bar.text = "hi"; bar.press(); s.clock.advance(5)
        #expect(bar.flight && changes > afterGate, "a request of the bar in flight: the sheet is drawn again")
        try await BarFixtures.settle(bar)
    }

    @Test func theIndexPollRedrawsTheSheetForAStateNothingPublishes() async throws {
        let s = try await E.make()
        var changes = 0
        let watch = s.model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index())
        #expect(changes >= 1, "the agent's state is read live, so each read of the index draws the sheet again")
        s.model.close()
        changes = 0
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index())
        #expect(changes == 0, "a closed sheet draws nothing")
    }

    @Test func aBarThatIsReplacedWhileTheSheetIsOpenIsFollowedFromTheNextIndexRead() async throws {
        let s = try await E.make()
        let other = MessageBarModel(clock: s.clock, drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender(), gate: OpenSendGate())
        s.host.bar = other
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index())
        var changes = 0
        let watch = s.model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        other.sender = nil
        #expect(changes >= 1)
    }

    @Test func aTapOnASendTheBarTurnedOffSaysWhyInsteadOfDoingNothing() async throws {
        let s = try await E.make()
        s.model.fill()
        #expect(s.model.canSend)
        s.bar?.gate = E.Blocked()
        s.model.send()
        #expect(s.model.result?.ok == false && s.model.result?.text.contains("permission prompt") == true)
        #expect(await s.sender?.calls.isEmpty == true)
        s.clock.advance(6.1)
        #expect(s.model.result == nil, "the words go after a moment: the reason itself stays under the dock")
    }

    // MARK: The bars' send hold (the sheet's Send is part of it: one message of a conversation on its way at a time)

    static let onItsWay = "Another message is on its way to this agent. Wait a moment."

    @Test(arguments: [false, true]) func sendWaitsWhileAMessageOfTheConversationIsInItsUndoWindow(inAnotherBar: Bool) async throws {
        let s = try await E.make()
        s.model.fill()
        let dock = try #require(s.bar)
        dock.setConversation(s.host.entry)
        let other = MessageBarModel(clock: s.clock, drafts: dock.drafts, sender: dock.sender, gate: OpenSendGate(), hold: dock.hold)
        other.setConversation(s.host.entry)
        let bar = inAnotherBar ? other : dock
        var changes = 0
        let watch = s.model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        bar.text = "hi"; bar.press()
        #expect(changes >= 1, "a window begins: the sheet is drawn again")
        #expect(!s.model.canSend && s.model.why?.text == Self.onItsWay)
        s.model.send()
        #expect(await s.sender?.calls.isEmpty == true && !s.model.isSending, "nothing leaves the sheet while the message is held")
        let inWindow = changes
        s.clock.advance(5); try await BarFixtures.settle(bar)
        #expect(changes > inWindow && s.model.sendReason == nil && s.model.canSend)
        #expect(await s.sender?.calls.map(\.text) == ["hi"])
    }

    @Test func theSheetsRequestTakesTheConversationWhileItRuns() async throws {
        let held = HeldSender()
        let s = try await E.make(sender: held)
        s.model.fill()
        let bar = try #require(s.bar)
        bar.setConversation(s.host.entry)
        bar.text = "hi"
        s.model.send()
        for _ in 0..<2000 where !(await held.isWaiting) { await Task.yield() }
        #expect(!bar.canSend, "the bar sends nothing while the sheet's answers are on their way")
        #expect(bar.dockStatus()?.words.hasSuffix("sending\u{2026}") == true, "\(bar.dockStatus()?.words ?? "nothing")")
        #expect(bar.pendingCopies(turns: []).isEmpty, "no bar typed it: no faded copy, as the page's sheet lays none")
        #expect(s.model.why?.text.hasPrefix("Send goes straight to") == true, "its own send is not a reason to wait")
        await held.answer(.sent(SentInfo(label: "Atlas", agent: "idle", delivery: .delivered)))
        try await E.settle(s.model)
        #expect(bar.canSend && s.model.result?.ok == true && bar.text == "hi")
    }

    @Test func aSheetSendThatFailsGivesTheConversationBack() async throws {
        let s = try await E.make(sender: FixtureSender { _ in .refused(code: "no_pane", message: "No pane.") })
        s.model.fill()
        let bar = try #require(s.bar)
        bar.setConversation(s.host.entry)
        bar.text = "hi"
        s.model.send(); try await E.settle(s.model)
        #expect(bar.canSend && bar.resultText == nil && s.model.canSend, "the sheet says why itself; the bar says nothing")
    }

    @Test func thePicksHaveAStoreOfTheirOwnSoManySheetsNeverPushOutTheBarsDrafts() async throws {
        let suite = "dev.local.conn.sheet-picks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = 1_800_000_000.0
        let barDrafts = DraftStore(storage: DefaultsDraftStorage(defaults: defaults), now: { now })
        barDrafts.put("an-agent-not-visited", Draft(text: "words I have not sent", sid: "an-agent-not-visited"))
        now += 2 * 86_400
        let picks = DraftStore(storage: SheetPickStorage(defaults: defaults), now: { now })
        for n in 0..<60 { picks.put("tr-q:s:\(n)", Draft(text: "{\"A1\":\"a\"}", sid: "s")); now += 1 }
        #expect(barDrafts.draft("an-agent-not-visited")?.text == "words I have not sent", "60 sheets later the bar's older draft is still there")
        #expect(picks.draft("tr-q:s:59") != nil && picks.draft("tr-q:s:0") == nil, "the picks keep their own 50")
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("conn.reader.sheet:") }.count == 50)
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("conn.reader.draft:tr-q") }, "and they sit under their own prefix")
    }

    @Test func choosingAnotherSheetWhileARebuildIsBeingReadKeepsTheChoice() async throws {
        let other = E.sheet(at: E.at - 3600, title: "Older")
        let s = try await E.make([E.sheet(), other])
        try E.write([E.sheet(title: "Review, rebuilt"), other], to: s.folder)
        s.model.noteIndex(try await FolderReaderSource(folder: s.folder).index())   // a read begins for the sheet that is open
        s.model.select("aaaaaaaa:\(Int(E.at) - 3600)")                              // the person chooses the other one before it ends
        await s.model.opened()
        #expect(s.model.current?.title == "Older" && s.model.openID == "aaaaaaaa:\(Int(E.at) - 3600)", "the read does not bring the old sheet back")
        #expect(s.model.sheets.first { $0.id == E.sheetID }?.title == "Review, rebuilt", "and the rebuild was taken in")
    }

    @Test func aWriteMyOwnBoxThatCameBackFromADraftStaysOpenWhileItIsEdited() async throws {
        let s = try await E.make()
        s.model.setOwn("A1", "my own words")
        s.model.close()
        s.model.open(E.sheetID); await s.model.opened()
        let card = s.model.current!.cards[0]
        #expect(s.model.isCustom(card) && s.model.ownBoxOpen(card), "the saved custom answer shows its box")
        s.model.setOwn("A1", "")
        #expect(s.model.picks["A1"] == nil && s.model.ownBoxOpen(card), "its words were cleared: the box is still there for the next ones")
        s.model.setOwn("A1", "a")
        #expect(s.model.ownBoxOpen(card), "so is it when what is typed is one of the choices")
    }

    @Test func theMarkdownViewIsEquatableByItsTextSoTheSheetParsesItWhenItChangesAndNotOnEveryPick() {
        #expect(SheetMarkdownView("## A\n\ntext") == SheetMarkdownView("## A\n\ntext"))
        #expect(SheetMarkdownView("## A") != SheetMarkdownView("## B") && SheetMarkdownView("a", size: 13) != SheetMarkdownView("a", size: 14))
    }

}
