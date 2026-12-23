// Two bars that show one conversation (the Reader column's and a Watch column's), built as the app builds them: one sender, one draft store and one send
// hold (slice D2b). The conversation has one box: both bars show the same words, pointer and photos (slice D2b-limits, D2L-7 and D2L-8). One message
// must leave once, and no word typed is lost, whatever either bar is asked to do.
import Testing
#if canImport(AppKit)
import AppKit
import SwiftUI
#endif
import Foundation
@testable import ConnReader

@MainActor @Suite("Message bar: two bars on one conversation") struct TwoBarsTests {
    typealias F = BarFixtures
    static let stillInBox = "Undone: it was never sent. Your message is still in the box."
    let cleared = "cccccccc-0000-4000-8000-000000000003"

    func two(_ sender: ReaderSending) -> (reader: MessageBarModel, column: MessageBarModel, clock: ManualClock) {
        let clock = ManualClock()
        let reader = MessageBarModel(clock: clock, drafts: DraftStore(storage: MemoryDraftStorage(), now: { clock.time }), sender: sender, gate: OpenSendGate())
        let column = MessageBarModel(clock: clock, drafts: reader.drafts, sender: sender, gate: OpenSendGate(), hold: reader.hold)
        reader.setConversation(F.entry())
        column.setConversation(F.entry())
        return (reader, column, clock)
    }

    /// Both boxes hold the words: typed in the Reader column's, then the Watch column comes to the conversation.
    func type(_ words: String, into reader: MessageBarModel, thenShow column: MessageBarModel) {
        column.setConversation(F.entry(F.other, pane: "Beta"))
        reader.text = words
        column.setConversation(F.entry())
    }

    func photos(_ bar: MessageBarModel) -> PhotosExtension { bar.extensions.compactMap { $0 as? PhotosExtension }.first! }
    func addPhoto(to bar: MessageBarModel) {
        bar.uploader = FixtureUploader()
        _ = photos(bar).add([PickedFile(name: "a.png", type: "image/png", data: TestImages.png(8))])
    }
    func batch(_ bar: MessageBarModel) -> BatchExtension { bar.extensions.compactMap { $0 as? BatchExtension }.first! }

    @Test func pressingSendInBothBarsSendsOnce() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        type("hello there", into: reader, thenShow: column)
        #expect(column.text == "hello there")
        reader.press()
        #expect(column.heldHere && column.isHeld && !column.boxEnabled && !column.canSend)
        #expect(column.statusLine()?.stage == .window)
        column.press()
        clock.advance(5); try await F.settle(reader)
        let first = await sender.calls
        #expect(first.map(\.text) == ["hello there"])
        #expect(column.text.isEmpty && !column.canSend && !column.isHeld, "the copy left with the message")
        #expect(column.pendingCopies(turns: []).first?.line.say.hasSuffix("fixture agent has it \u{00B7} too late to undo here") == true)
        column.press()
        clock.advance(60)
        let after = await sender.calls
        #expect(after.count == 1)
        column.setConversation(F.entry(F.other, pane: "Beta"))
        column.setConversation(F.entry())
        #expect(column.text.isEmpty && reader.text.isEmpty, "the copy does not come back as a draft")
    }

    @Test func undoAndNowWorkFromTheOtherBar() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        type("take it back", into: reader, thenShow: column)
        reader.press()
        #expect(column.handle(.escape))
        #expect(!reader.isHeld && !column.isHeld)
        #expect(reader.resultText == Self.stillInBox && column.resultText == Self.stillInBox)
        #expect(reader.text == "take it back" && column.text == "take it back")
        clock.advance(60)
        let none = await sender.calls
        #expect(none.isEmpty)
        reader.press()
        column.sendNow()
        try await F.settle(reader)
        let one = await sender.calls
        #expect(one.count == 1 && reader.text.isEmpty && column.text.isEmpty)
    }

    @Test func aColumnThatGoesTakesBackOnlyItsOwnMessage() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        reader.text = "from the reader"
        reader.press()
        column.withdraw()
        #expect(reader.heldHere, "another bar's message is not the column's to take back")
        clock.advance(5); try await F.settle(reader)
        column.text = "from the column"
        column.press()
        #expect(reader.heldHere)
        column.withdraw()
        #expect(!reader.isHeld && !column.isHeld)
        clock.advance(60)
        let calls = await sender.calls
        #expect(calls.map(\.text) == ["from the reader"])
    }

    @Test(arguments: [true, false]) func writesGoingOffInTheWindowEndsItAndBothBarsSayWhy(sentFromColumn: Bool) async {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        column.followSender(of: reader)
        let (from, other) = sentFromColumn ? (column, reader) : (reader, column)
        from.text = "hold this"
        from.press()
        #expect(other.heldHere && other.dockSay() == "Sending in 5 s \u{00B7} Undo takes it back" && other.toLine == nil, "the other bar draws the window's own line")
        reader.sender = nil
        #expect(!from.isHeld && !other.isHeld && from.dockSay() == nil && other.dockSay() == nil)
        #expect(from.resultText == WritesWords.heldAndOff && other.resultText == WritesWords.heldAndOff, "off is why it was taken back, not an Undo")
        #expect(from.text == "hold this")
        clock.advance(10)
        #expect(await sender.calls.isEmpty && !from.flight)
        reader.sender = sender
        #expect(from.canSend, "writes back on: the words are still there to send")
    }

    @Test func theOtherBarSaysTheRequestIsOnItsWayInThePagesWords() async throws {
        let (reader, column, clock) = two(FixtureSender())
        reader.text = "hello"
        reader.press()
        clock.advance(5)
        #expect(column.dockSay() == "To Atlas \u{00B7} sending\u{2026}")
        try await F.settle(reader)
        #expect(column.dockSay() == nil)
    }

    @Test func aRefusalComesBackToBothBoxesAndBothSayWhy() async throws {
        let why = "No live Herdr pane is running that session, so nothing was sent."
        let sender = FixtureSender { _ in .refused(code: "no_pane", message: why) }
        let (reader, column, clock) = two(sender)
        type("keep me", into: reader, thenShow: column)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(reader.text == "keep me" && column.text == "keep me")
        #expect(reader.resultText == why && column.resultText == why)
        column.setConversation(F.entry(F.other, pane: "Beta"))
        column.setConversation(F.entry())
        #expect(column.text == "keep me")
    }

    @Test func aBarThatWasAwayKeepsNoOldLineOnceTheOtherBarSends() async throws {
        let why = "No live Herdr pane is running that session, so nothing was sent."
        let (reader, column, clock) = two(FixtureSender { _ in .refused(code: "no_pane", message: why) })
        reader.text = "keep me"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(reader.resultText == why)
        reader.setConversation(F.entry(F.other, pane: "Beta"))
        column.sender = FixtureSender()
        column.press()
        clock.advance(5); try await F.settle(column)
        reader.setConversation(F.entry())
        #expect(reader.resultText == nil && reader.statusLine() == nil && reader.text.isEmpty)
    }

    @Test func aBarThatComesWhileTheRequestRunsWaitsAndGetsTheAnswer() async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        column.setConversation(F.entry(F.other, pane: "Beta"))
        reader.text = "in flight"
        reader.press(); clock.advance(5)
        for _ in 0..<2000 where !(await held.isWaiting) { await Task.yield() }
        column.setConversation(F.entry())
        #expect(column.sendingHere && !column.heldHere && column.text.isEmpty && column.pendingCopies(turns: []).first?.line.stage == .flying)
        column.text = "more"
        #expect(!column.canSend)
        await held.answer(.mayHaveRun("No answer came back."))
        try await F.settle(reader)
        #expect(column.uncertainText == "in flight" && column.text == "more" && column.canSend)
    }

    @Test func aClearSeenByOneBarStillHoldsForBoth() {
        let (reader, column, _) = two(FixtureSender())
        reader.text = "held"
        reader.press()
        column.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(column.heldHere && reader.heldHere)
    }

    @Test func aClearSeenByTheOtherBarFirstDoesNotBringTheSentWordsBack() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        type("once only", into: reader, thenShow: column)
        reader.press()
        column.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        clock.advance(5); try await F.settle(reader)
        reader.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(reader.text.isEmpty && column.text.isEmpty && !reader.canSend && !column.canSend)
        let calls = await sender.calls
        #expect(calls.count == 1)
    }

    @Test func aBatchSentAfterAClearTheOtherBarSawFirstLeavesOnce() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        reader.text = "one"; _ = batch(reader).add()
        reader.text = "two"; _ = batch(reader).add()
        reader.press()
        column.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        clock.advance(5); try await F.settle(reader)
        reader.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(batch(column).items.isEmpty && batch(reader).items.isEmpty && !column.canSend && !reader.canSend)
        let calls = await sender.calls
        #expect(calls.count == 1 && calls[0].text.hasPrefix("2 comments:"))
    }

    @Test func aRefusedBatchComesBackOnceUnderTheNewId() async throws {
        let sender = FixtureSender { _ in .refused(code: "no_pane", message: "No pane.") }
        let (reader, column, clock) = two(sender)
        reader.text = "one"; _ = batch(reader).add()
        reader.text = "two"; _ = batch(reader).add()
        reader.press()
        column.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        clock.advance(5); try await F.settle(reader)
        #expect(batch(column).items.map(\.typed) == ["one", "two"])
        reader.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(batch(reader).items.map(\.typed) == ["one", "two"])
    }

    @Test func theOtherBarsNewsNeverReplacesWordsThatMayHaveGone() async throws {
        let sender = FixtureSender { _ in .mayHaveRun("No answer came back.") }
        let (reader, column, clock) = two(sender)
        reader.text = "maybe gone"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(reader.uncertainText == "maybe gone")
        column.text = "next"
        column.press()
        column.undo()
        #expect(reader.uncertainText == "maybe gone")
        #expect(column.resultText == Self.stillInBox)
    }

    @Test func eachConversationKeepsItsOwnLineBesideWordsThatMayHaveGone() async throws {
        let why = "No pane."
        let sender = FixtureSender { call in
            if call.session == BarFixtures.conv { return .mayHaveRun("No answer came back.") }
            if call.text == "refuse me" { return .refused(code: "no_pane", message: "No pane.") }
            return .sent(SentInfo(label: "fixture agent", agent: "idle", delivery: .delivered))
        }
        let (reader, column, clock) = two(sender)
        let beta = F.entry(F.other, pane: "Beta")
        let warning = "No answer came back. Your message is below: copy it before you try again."
        reader.text = "maybe gone"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        reader.setConversation(beta)
        column.setConversation(beta)
        column.text = "refuse me"
        column.press()
        clock.advance(5); try await F.settle(column)
        #expect(reader.text == "refuse me" && reader.resultText == why && reader.uncertainText == nil)
        reader.setConversation(F.entry())
        #expect(reader.resultText == warning && reader.uncertainText == "maybe gone")
        reader.setConversation(beta)
        #expect(reader.resultText == why)
        column.text = "send me"
        column.press()
        clock.advance(5); try await F.settle(column)
        #expect(reader.pendingCopies(turns: []).first?.line.say.hasSuffix("fixture agent has it \u{00B7} too late to undo here") == true)
        column.text = "take back"
        column.press()
        reader.undo()
        #expect(reader.resultText == Self.stillInBox)
        reader.setConversation(F.entry())
        #expect(reader.resultText == warning && reader.uncertainText == "maybe gone")
    }

    @Test func aRefusedReplyKeepsTheWordsThatMayHaveGone() async throws {
        let sender = FixtureSender { _ in .mayHaveRun("No answer came back.") }
        let (reader, column, clock) = two(sender)
        reader.text = "maybe gone"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        column.text = "next"
        column.press()
        #expect(!reader.point(DraftTarget(title: "t", pointer: "p: ")))
        #expect(reader.notice?.words == "The message is in its Undo window. Undo it first, or wait a moment.")
        column.undo()
        #expect(reader.uncertainText == "maybe gone")
    }

    /// The box is taken by the time the words come back: what was typed meanwhile, in either bar, stays, and the sent words go into the batch once.
    @Test func wordsTypedWhileTheRequestRunsStayAndTheSentOnesGoIntoTheBatch() async throws {
        let (reader, column, clock) = two(refusing)
        reader.text = "fix it "
        reader.press()
        clock.advance(5)
        column.text = "typed meanwhile"
        reader.setConversation(beta)
        try await F.settle(reader)
        #expect(column.text == "typed meanwhile" && batch(column).items.map(\.typed) == ["fix it"])
        column.setConversation(beta)
        reader.setConversation(F.entry())
        #expect(reader.text == "typed meanwhile" && batch(reader).items.map(\.typed) == ["fix it"])
    }

    @Test func aBatchThatComesBackLeavesTheBoxTypedSinceAlone() async throws {
        let (reader, column, clock) = two(refusing)
        reader.text = "one"; _ = batch(reader).add()
        reader.press()
        clock.advance(5)
        column.text = "my own"
        try await F.settle(reader)
        #expect(reader.text == "my own" && column.text == "my own" && column.target == nil)
        #expect(batch(column).items.map(\.typed) == ["one"] && batch(reader).items.map(\.typed) == ["one"])
    }

    @Test func wordsThatComeBackKeepTheirPointerInBothBars() async throws {
        let (reader, column, clock) = two(refusing)
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        reader.text = "yes"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        for bar in [reader, column] { #expect(bar.text == "yes" && bar.target?.title == "one") }
    }

    @Test(arguments: ["", "mine"]) func aBoxGivenAnotherReplyMeanwhileKeepsItAndTheSentWordsGoIntoTheBatch(words: String) async throws {
        let (reader, column, clock) = two(refusing)
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        reader.text = "yes"
        reader.press()
        clock.advance(5)
        column.point(DraftTarget(title: "two", pointer: "Re two: "))
        column.text = words
        try await F.settle(reader)
        for bar in [reader, column] {
            #expect(bar.text == words && bar.target?.title == "two" && !bar.outgoing.contains("Re two: yes"))
            #expect(batch(bar).items.map(\.typed) == ["yes"])
        }
    }

    @Test(arguments: [false, true]) func bothBarsSayTheWordsAreBackInTheBox(withPhoto: Bool) async throws {
        let sender = FixtureSender { _ in .sent(SentInfo(label: "Atlas", agent: "idle", delivery: .notDelivered)) }
        let (reader, column, clock) = two(sender)
        reader.text = "see this"
        if withPhoto { addPhoto(to: reader) }
        reader.press()
        clock.advance(5); try await F.settle(reader)
        let inBox = "Atlas did not take that message. It is back in your box: check the pane before you send it again."
        for bar in [reader, column] {
            #expect(bar.resultText == inBox && bar.text == "see this" && photos(bar).photos.count == (withPhoto ? 1 : 0))
        }
    }

    @Test func aReplyRefusedForAnotherConversationsWindowGoesWithThatWindow() async throws {
        let (reader, _, clock) = two(FixtureSender())
        reader.text = "for atlas"
        reader.press()
        reader.setConversation(F.entry(F.other, pane: "Beta"))
        #expect(!reader.point(DraftTarget(title: "t", pointer: "p: ")))
        #expect(reader.resultText == "Another message is in its Undo window. Wait a moment.")
        clock.advance(5); try await F.settle(reader)
        #expect(reader.resultText == nil)
    }

    @Test func theOtherBarsWindowClosesAnOpenQuestion() {
        let (reader, column, _) = two(FixtureSender())
        column.text = "/clear"
        column.press()
        #expect(column.commandOpen == "/clear")
        reader.text = "hello"
        reader.press()
        #expect(column.commandOpen.isEmpty && column.commandQuestion.isEmpty && column.heldHere)
    }

    @Test func wordsThatLeftWithPhotosComeBackToEveryBarWithThem() async throws {
        let (reader, column, clock) = two(refusing)
        type("see this", into: reader, thenShow: column)
        addPhoto(to: reader)
        reader.press()
        clock.advance(5)
        reader.setConversation(beta)
        try await F.settle(reader)
        #expect(column.text == "see this" && photos(column).photos.count == 1 && column.resultText == "No pane.")
        column.setConversation(beta)
        reader.setConversation(F.entry())
        #expect(reader.text == "see this" && photos(reader).photos.count == 1)
    }

    @Test func anotherConversationSendsAtTheSameTime() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        column.setConversation(F.entry(F.other, pane: "Beta"))
        reader.text = "for atlas"
        reader.press()
        column.text = "for beta"
        #expect(column.canSend && !column.isHeld)
        column.press()
        clock.advance(5); try await F.settle(reader); try await F.settle(column)
        let calls = await sender.calls
        #expect(calls.count == 2 && Set(calls.map(\.session)) == [F.conv, F.other])
    }

    @Test func aBatchBothBarsReadGoesOnce() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        reader.text = "one"; _ = batch(reader).add()
        reader.text = "two"; _ = batch(reader).add()
        reader.press()
        #expect(!column.canSend)
        column.press()
        clock.advance(5); try await F.settle(reader)
        column.press()
        clock.advance(60)
        let calls = await sender.calls
        #expect(calls.count == 1 && calls[0].text.hasPrefix("2 comments:"))
        #expect(column.outgoing.isEmpty && batch(column).items.isEmpty)
    }

    @Test func theFadedCopyShowsInBothBarsAndADismissTakesItFromBoth() async throws {
        let (reader, column, clock) = two(FixtureSender())
        reader.text = "seen twice"
        reader.press()
        #expect(column.pendingCopies(turns: []).map(\.text) == ["seen twice"] && column.pendingCopies(turns: []).first?.line.actions == [.undo, .now])
        clock.advance(5); try await F.settle(reader)
        let id = try #require(reader.pendingCopies(turns: []).first?.id)
        #expect(column.pendingCopies(turns: []).map(\.id) == [id])
        column.dismissCopy(id)
        #expect(reader.pendingCopies(turns: []).isEmpty && column.pendingCopies(turns: []).isEmpty)
    }

    @Test func addIsOffWhileTheOtherBarsMessageIsOnItsWay() async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        reader.text = "in flight"
        reader.press(); clock.advance(5)
        for _ in 0..<2000 where !(await held.isWaiting) { await Task.yield() }
        column.text = "next"
        #expect(column.sendingHere && !batch(column).canAdd && column.dockStatus()?.words == "To Atlas \u{00B7} sending\u{2026}")
        await held.answer(.notSent("Not sent: the reader could not be reached."))
        try await F.settle(reader)
        #expect(batch(column).canAdd)
    }

    // MARK: The limits D2b left (two bars, words that do not go), and what the first review found

    /// Where `words` stand for a person looking at `bar`: its box, and each comment kept for its conversation. 1 means kept once; 0 is lost, 2 is ready to
    /// go twice.
    func places(of words: String, in bar: MessageBarModel) -> Int {
        (bar.text.contains(words) ? 1 : 0) + comments(bar).filter { $0.contains(words) }.count
    }
    /// The comments kept for the conversation `bar` is on, read from the store (a bar's own list is read again only when its box changes).
    func comments(_ bar: MessageBarModel) -> [String] { BatchStore(storage: bar.drafts.storage).items(bar.conversation ?? F.conv).map(\.typed) }

    /// Answers the request `bar` has in flight.
    func answer(_ held: HeldSender, _ bar: MessageBarModel, with outcome: SendOutcome = .refused(code: "no_pane", message: "No pane.")) async throws {
        for _ in 0..<2000 where !(await held.isWaiting) { await Task.yield() }
        await held.answer(outcome)
        try await F.settle(bar)
    }

    enum WhileItRuns: String, CaseIterable { case pressesReply, pressesReplyAndTypes, leaves }

    /// The pointer limit: the sending bar is away and, while the request runs, the other bar takes a pointer of its own.
    @Test(arguments: WhileItRuns.allCases) func returnedWordsNeverStandUnderAnotherPointer(_ then: WhileItRuns) async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        reader.text = "yes"
        reader.press()
        clock.advance(5)
        reader.setConversation(beta)
        switch then {
        case .pressesReply: column.point(DraftTarget(title: "two", pointer: "Re two: "))
        case .pressesReplyAndTypes: column.point(DraftTarget(title: "two", pointer: "Re two: ")); column.text = "mine"
        case .leaves: column.setConversation(beta)
        }
        try await answer(held, reader)
        column.setConversation(F.entry())
        reader.setConversation(F.entry())
        for bar in [reader, column] {
            #expect(!bar.outgoing.contains("Re two: yes"), "what Send would type never puts the returned words under the other pointer")
        }
        #expect(places(of: "yes", in: reader) == 1, "kept once: \(reader.text) / \(comments(reader))")
    }

    enum AfterItsBack: String, CaseIterable { case typesMore, leavesTheConversation, pressesAnotherReply }

    /// Words that came back are in the one box: whatever the other bar does next, they are kept once.
    @Test(arguments: AfterItsBack.allCases) func theOtherBarNeverWritesOverTheWordsThatCameBack(_ then: AfterItsBack) async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        reader.text = "yes"
        reader.press()
        clock.advance(5)
        reader.setConversation(beta)
        try await answer(held, reader)
        #expect(column.text == "yes" && column.target?.title == "one")
        switch then {
        case .typesMore: column.text = "yes, and more"
        case .leavesTheConversation: column.setConversation(beta)
        case .pressesAnotherReply: column.point(DraftTarget(title: "three", pointer: "Re three: "))
        }
        column.setConversation(beta)
        reader.setConversation(F.entry())
        #expect(places(of: "yes", in: reader) == 1, "kept once: \(reader.text) / \(comments(reader))")
    }

    @Test(arguments: [false, true]) func anUndoneMessageSurvivesTheOtherBarLeavingInsideTheWindow(senderCameBack: Bool) {
        let (reader, column, _) = two(FixtureSender())
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        reader.text = "yes"
        reader.press()
        reader.setConversation(beta)
        column.setConversation(beta)
        if senderCameBack { reader.setConversation(F.entry()) }
        reader.undo()
        reader.setConversation(beta)
        reader.setConversation(F.entry())
        #expect(reader.text == "yes" && reader.target?.title == "one" && comments(reader).isEmpty, "\(reader.text) / \(comments(reader))")
    }

    @Test(arguments: [false, true]) func aMessageSentAgainIsNeverAlsoInTheBatch(undone: Bool) async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        reader.text = "yes"
        reader.press()
        clock.advance(5)
        try await answer(held, reader)
        reader.press()
        reader.setConversation(beta)
        column.setConversation(beta)
        if undone {
            reader.undo()
        } else {
            clock.advance(5)
            try await answer(held, reader, with: .sent(SentInfo(label: "Atlas", delivery: .delivered)))
        }
        reader.setConversation(F.entry())
        #expect(reader.text == (undone ? "yes" : "") && comments(reader).isEmpty, "\(reader.text) / \(comments(reader))")
    }

    @Test func aColumnClosedInsideItsWindowLeavesItsWords() {
        let (reader, column, _) = two(FixtureSender())
        column.text = "yes"
        column.press()
        column.withdraw()
        #expect(reader.text == "yes" && reader.canSend)
    }

    /// A box left behind on another conversation never brings sent words back.
    @Test func wordsSentFromOneBarNeverComeBackWithTheOther() async throws {
        let (reader, column, clock) = two(FixtureSender())
        type("hello", into: reader, thenShow: column)
        reader.text = "hello world"
        column.setConversation(beta)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        column.setConversation(F.entry())
        #expect(column.text.isEmpty && reader.text.isEmpty && comments(reader).isEmpty, "\(column.text) / \(comments(reader))")
    }

    /// After a `/clear` the other bar saw, words that come back reach its box and are kept once.
    @Test func wordsThatComeBackSurviveAClear() async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        reader.text = "yes"
        reader.press()
        clock.advance(5)
        reader.setConversation(beta)
        column.setConversation(after)
        try await answer(held, reader)
        #expect(column.text == "yes")
        column.setConversation(beta)
        reader.setConversation(after)
        #expect(reader.text == "yes" && comments(reader).isEmpty, "\(reader.text) / \(comments(reader))")
    }

    // MARK: One box per conversation (D2L-7): the orders the second review found, and what the one box has to keep

    var beta: LiveIndex.Entry { F.entry(F.other, pane: "Beta") }
    var after: LiveIndex.Entry { F.entry(cleared, ids: [cleared, F.conv]) }
    var refusing: FixtureSender { FixtureSender { _ in .refused(code: "no_pane", message: "No pane.") } }

    /// Add in one bar left the other bar's copy, which was written back when that column closed or moved, and filed again.
    @Test(arguments: [false, true]) func wordsAddedInOneBarAreNeverSentAgainFromTheOther(columnCloses: Bool) async throws {
        let (reader, column, clock) = two(refusing)
        type("abc", into: reader, thenShow: column)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(reader.text == "abc" && column.text == "abc")
        #expect(batch(reader).add())
        #expect(column.text.isEmpty, "the words left the one box")
        if columnCloses { column.withdraw() } else { column.setConversation(beta) }
        reader.text = "def"
        #expect(comments(reader) == ["abc"] && reader.text == "def", "\(reader.text) / \(comments(reader))")
    }

    /// A pointer taken off in one bar made the next keystroke in the other file words that box still showed.
    @Test func aPointerTakenOffInOneBarNeverFilesTheWordsStillInTheBox() async throws {
        let (reader, column, clock) = two(refusing)
        reader.point(DraftTarget(title: "one", pointer: "Re one: "))
        type("abc", into: reader, thenShow: column)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        reader.dropPointer()
        #expect(column.target == nil && column.text == "abc")
        reader.setConversation(beta)
        column.text = "abcd"
        #expect(comments(column).isEmpty && column.outgoing == "abcd", "\(column.outgoing) / \(comments(column))")
    }

    /// A short word in one box was gone when the other box's typing passed through it.
    @Test func aWordTypedInOneBarIsInTheOtherAtOnce() {
        let (reader, column, _) = two(FixtureSender())
        column.text = "ok"
        #expect(reader.text == "ok")
        reader.text = "okay, run the tests"
        column.setConversation(beta)
        column.setConversation(F.entry())
        #expect(column.text == "okay, run the tests" && comments(column).isEmpty)
    }

    /// After a refused send a copy that was behind was merged with the returned words, so part of the message was in the box twice.
    @Test func wordsThatComeBackStandOnceInEveryBox() async throws {
        let (reader, column, clock) = two(refusing)
        type("hello", into: reader, thenShow: column)
        reader.text = "hello world"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(reader.text == "hello world" && column.text == "hello world", "\(column.text)")
    }

    /// Words an Undo put into the comments were missing from the other bar's list, though its Send typed them. Nothing is filed: they never left the box.
    @Test func anUndoneMessageStaysInTheOneBox() {
        let (reader, column, _) = two(FixtureSender())
        column.text = "mine"
        reader.text = "yes"
        reader.press()
        column.setConversation(beta)
        column.setConversation(F.entry())
        reader.setConversation(beta)
        column.undo()
        reader.setConversation(F.entry())
        #expect(column.text == "yes" && reader.text == "yes" && comments(column).isEmpty, "\(column.text) / \(reader.text) / \(comments(column))")
        #expect(column.resultText == Self.stillInBox)
    }

    /// Photos are part of the box (D2L-8): whichever bar sends, the words go with their photo.
    @Test func sendingFromTheOtherBarCarriesThePhotos() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        column.uploader = FixtureUploader()
        reader.text = "see this"
        addPhoto(to: reader)
        #expect(column.text == "see this" && photos(column).photos.map(\.name) == ["a.png"])
        let photo = try #require(photos(column).photos.first)
        try await waitOnMain({ self.photos(column).thumbnail(for: photo) != nil }, sourceLocation: #_sourceLocation)
        column.press()
        clock.advance(5); try await F.settle(column)
        let calls = await sender.calls
        #expect(calls.map(\.text) == ["see this"] && calls.first?.images == ["saved-a.png"])
        #expect(photos(reader).photos.isEmpty && photos(column).photos.isEmpty)
    }

    @Test func aColumnThatClosesLeavesItsPhotosWithTheConversation() async throws {
        let sender = FixtureSender()
        let (reader, column, clock) = two(sender)
        column.text = "see this"
        addPhoto(to: column)
        column.withdraw()
        #expect(reader.text == "see this" && photos(reader).photos.count == 1)
        reader.uploader = FixtureUploader()
        reader.press()
        clock.advance(5); try await F.settle(reader)
        let calls = await sender.calls
        #expect(calls.count == 1 && calls.first?.images.count == 1)
    }

    @Test func aPhotoRemovedInOneBarIsGoneFromBothButNotWhileItIsOnItsWay() async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        addPhoto(to: reader)
        let key = try #require(photos(column).photos.first?.key)
        reader.press()
        clock.advance(5)
        for _ in 0..<2000 where !(await held.isWaiting) { await Task.yield() }
        photos(column).remove(key: key)
        #expect(photos(reader).photos.count == 1 && photos(column).photos.count == 1, "a photo on its way stays")
        try await answer(held, reader)
        photos(column).remove(key: key)
        #expect(photos(reader).photos.isEmpty && photos(column).photos.isEmpty)
    }

    /// A bar whose entry has not seen the `/clear` yet shows the same box, and what it types is not lost when it catches up.
    @Test func barsOnTheEarlierAndTheNewIdShareOneBox() {
        let (reader, column, _) = two(FixtureSender())
        column.setConversation(after)
        column.text = "a"
        #expect(reader.text == "a")
        column.setConversation(beta)
        reader.text = "ab"
        column.setConversation(after)
        #expect(column.text == "ab")
        column.setConversation(beta)
        reader.setConversation(after)
        #expect(reader.text == "ab")
    }

    @Test func aCommentEditedInOneBarGoesBackToItsPlaceFromTheOther() {
        let (reader, column, _) = two(FixtureSender())
        reader.text = "one"; _ = batch(reader).add()
        reader.text = "two"; _ = batch(reader).add()
        batch(reader).edit(at: 0)
        #expect(column.text == "one" && batch(column).boxNumber == 1)
        column.text = "one, changed"
        #expect(batch(column).add())
        #expect(comments(reader) == ["one, changed", "two"] && reader.text.isEmpty, "\(comments(reader))")
    }

    @Test func aCommentRemovedInOneBarLeavesTheOtherBarsList() {
        let (reader, column, _) = two(FixtureSender())
        reader.text = "one"; _ = batch(reader).add()
        reader.text = "two"; _ = batch(reader).add()
        #expect(batch(column).items.map(\.typed) == ["one", "two"])
        batch(reader).remove(at: 0)
        #expect(batch(column).items.map(\.typed) == ["two"])
        batch(column).clear()
        batch(column).clear()
        #expect(batch(reader).items.isEmpty)
    }

    // MARK: What the third review found: a `/clear` one bar learns first, the other bar's line, undo in the box

    /// The column reads the new id first; the reader's bar is still on the old one.
    @Test func afterAClearTheColumnSawFirstTheReaderStillSendsThePhotos() async throws {
        var images: [Int] = []
        let sender = FixtureSender { r in images.append(r.images.count); return .sent(SentInfo(label: "Atlas", delivery: .delivered)) }
        let (reader, column, clock) = two(sender)
        type("see this", into: reader, thenShow: column)
        addPhoto(to: reader)
        column.setConversation(after)
        #expect(photos(reader).photos.count == 1 && photos(column).photos.count == 1)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(images == [1] && photos(column).photos.isEmpty && photos(reader).photos.isEmpty, "\(images)")
        addPhoto(to: reader)
        #expect(photos(column).photos.count == 1, "a photo added by the bar on the old id shows in the other")
    }

    @Test(arguments: [false, true]) func afterAClearTheColumnSawFirstTheReaderStillSendsTheBatch(refused: Bool) async throws {
        var calls: [String] = []
        let sender = FixtureSender { r in calls.append(r.text); return refused ? .refused(code: "no_pane", message: "No pane.") : .sent(SentInfo(label: "Atlas", delivery: .delivered)) }
        let (reader, column, clock) = two(sender)
        reader.text = "one"; _ = batch(reader).add()
        reader.text = "go"
        column.setConversation(after)
        #expect(batch(reader).items.map(\.typed) == ["one"] && reader.outgoing.contains("one") && reader.outgoing.contains("go"), "\(reader.outgoing)")
        reader.text = "two"; _ = batch(reader).add()
        #expect(batch(column).items.map(\.typed) == ["one", "two"])
        reader.text = "go"
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(calls.count == 1 && ["one", "two", "go"].allSatisfy { calls[0].contains($0) }, "\(calls)")
        let kept = refused ? ["one", "two"] : []
        #expect(batch(reader).items.map(\.typed) == kept && batch(column).items.map(\.typed) == kept && column.text == (refused ? "go" : ""))
    }

    @Test func theOtherBarsLineGoesWhenTheBoxChanges() async throws {
        let (reader, column, clock) = two(refusing)
        type("abc", into: reader, thenShow: column)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        #expect(reader.resultText == "No pane." && column.resultText == "No pane.")
        reader.text = "abcd"
        #expect(reader.resultText == nil && column.resultText == nil, "\(column.resultText ?? "")")
    }

    @Test func aLineAboutWordsThatMayHaveGoneStaysWhenTheOtherBarTypes() async throws {
        let (reader, column, clock) = two(FixtureSender { _ in .mayHaveRun("No answer.") })
        type("abc", into: reader, thenShow: column)
        reader.press()
        clock.advance(5); try await F.settle(reader)
        reader.text = "new words"
        #expect(column.uncertainText == "abc" && reader.uncertainText == "abc")
    }

#if canImport(AppKit)
    /// The words another bar wrote replace the box's: an undo step from before them would cut or double them.
    @Test func undoInABoxNeverReachesIntoWordsItDidNotType() throws {
        let (reader, _, _) = two(FixtureSender())
        let box = BarNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        let coordinator = BarTextEditor(bar: reader, focused: .constant(false)).makeCoordinator()
        box.allowsUndo = true; box.delegate = coordinator; coordinator.textView = box
        box.insert("hello")
        #expect(box.undoManager?.canUndo == true)
        coordinator.show("goodbye world")
        box.undoManager?.undo()
        #expect(box.string == "goodbye world")
        box.setSelectedRange(NSRange(location: (box.string as NSString).length, length: 0))
        box.insert(" now")
        box.undoManager?.undo()
        #expect(box.string == "goodbye world", "what is typed in the box can still be undone there")
    }

    /// Another conversation's box has its own history, also when both boxes are empty as the bar moves.
    @Test func undoNeverBringsOneConversationsWordsIntoAnother() {
        let (reader, _, _) = two(FixtureSender())
        let box = BarNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        let coordinator = BarTextEditor(bar: reader, focused: .constant(false)).makeCoordinator()
        box.allowsUndo = true; box.delegate = coordinator; coordinator.textView = box
        coordinator.show(reader.text)
        coordinator.undo.groupsByEvent = false  // each step is its own event, as typing is
        func step(_ words: String) { coordinator.undo.beginUndoGrouping(); box.insert(words); coordinator.undo.endUndoGrouping() }
        step("for the first agent")
        box.setSelectedRange(NSRange(location: 0, length: (box.string as NSString).length))
        step("")
        #expect(reader.text.isEmpty && coordinator.undo.canUndo)
        reader.setConversation(beta)
        coordinator.show(reader.text)
        box.undoManager?.undo()
        #expect(box.string.isEmpty && reader.text.isEmpty, "\(reader.text)")
    }
#endif

    @Test func aClosedColumnWritesNothingAfterItIsGone() {
        let (reader, column, _) = two(FixtureSender())
        column.text = "old"
        column.withdraw()
        reader.text = "new"
        reader.setConversation(beta)
        column.setConversation(beta)
        reader.setConversation(F.entry())
        #expect(reader.text == "new")
    }

    @Test func aClosedColumnsRefusedMessageNeverWritesOverTheBoxTypedSince() async throws {
        let held = HeldSender()
        let (reader, column, clock) = two(held)
        column.text = "from the column"
        column.press()
        clock.advance(5)
        column.withdraw()
        reader.text = "typed since"
        try await answer(held, column)
        #expect(reader.text == "typed since" && comments(reader) == ["from the column"], "\(reader.text) / \(comments(reader))")
    }

    @Test func theOtherBarCountsTheWindowDown() {
        let (reader, column, clock) = two(FixtureSender())
        reader.text = "x"
        reader.press()
        let before = column.tick
        clock.advance(1.1)
        #expect(column.tick > before && column.holdLeft == 4)
        #expect(column.statusLine()?.say == "Sending in 4 s \u{00B7} nothing has left this app yet")
    }
}
