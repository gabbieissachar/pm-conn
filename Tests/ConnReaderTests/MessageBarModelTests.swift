import Testing
import Foundation
@testable import ConnReader

@MainActor @Suite("Message bar: the model") struct MessageBarModelTests {
    typealias F = BarFixtures

    func sender(_ bar: MessageBarModel) -> FixtureSender { bar.sender as! FixtureSender }

    // MARK: The window and the one send

    @Test func sendCountsAsUseForAWatchColumn() {
        let (bar, _) = F.bar()
        var used = 0
        bar.onUse = { used += 1 }
        bar.text = "hello there"
        bar.press()
        #expect(used == 1)
    }

    @Test func undoInsideTheWindowSendsNothing() async {
        let (bar, clock) = F.bar()
        bar.text = "hello there"
        bar.press()
        #expect(bar.heldHere && bar.isHeld && !bar.boxEnabled && bar.statusLine()?.stage == .window)
        clock.advance(3)
        bar.undo()
        clock.advance(60)
        #expect(await sender(bar).calls.isEmpty && !bar.isHeld)
        #expect(bar.text == "hello there" && bar.boxEnabled && bar.resultText == "Undone: it was never sent. Your message is still in the box.")
    }

    @Test func anUndoneLineStaysInItsConversationAndAnotherShowsItsOwnReason() {
        struct BlockedOther: SendGate {
            func readiness(for entry: LiveIndex.Entry) -> SendReadiness {
                entry.id == BarFixtures.other ? .refused("Bravo is waiting at a permission prompt or question. Answer it in Herdr first.") : .ready(SendNames.name(of: entry))
            }
        }
        let (bar, _) = F.bar(gate: BlockedOther())
        bar.text = "hi"
        bar.press()
        bar.undo()
        #expect(bar.resultText == "Undone: it was never sent. Your message is still in the box.")
        bar.setConversation(F.entry(F.other, pane: "Bravo"))
        #expect(bar.resultText == nil, "the other conversation never had that message")
        #expect(bar.disabledReason == "Bravo is at a permission prompt or question. Answer it in Herdr first.")
        bar.setConversation(F.entry())
        #expect(bar.resultText == "Undone: it was never sent. Your message is still in the box." && bar.text == "hi")
    }

    @Test func theWindowEndsAndTheMessageGoesOnceExactlyAsTyped() async throws {
        let (bar, clock) = F.bar()
        bar.text = "  hello there \n"
        bar.press()
        clock.advance(4.9)
        #expect(await sender(bar).calls.isEmpty, "nothing is asked of the sender until the window ends")
        clock.advance(0.2)
        #expect(bar.flight && bar.text.isEmpty, "the box is cleared as the message leaves")
        try await F.settle(bar)
        #expect(await sender(bar).calls == [FixtureSender.Call(session: F.conv, text: "hello there", images: [])])
        guard case .sent(let rec)? = bar.result else { Issue.record("not sent"); return }
        #expect(rec.label == "fixture agent" && rec.delivered == "delivered")
        #expect(bar.pendingCopies(turns: []).first?.line.say.hasSuffix("fixture agent has it \u{00B7} too late to undo here") == true)
    }

    @Test func sendNowGoesAtOnce() async throws {
        let (bar, _) = F.bar()
        bar.text = "now"
        bar.press(); bar.sendNow()
        try await F.settle(bar)
        #expect(await sender(bar).calls.count == 1)
    }

    @Test func aHeldOrFlyingMessageBlocksASecondSoOneRequestIsMade() async throws {
        let (bar, clock) = F.bar()
        bar.text = "once"
        bar.press(); bar.press(); bar.press()
        #expect(!bar.canSend, "Send is Undo while held")
        clock.advance(5)
        bar.text = "twice"
        #expect(!bar.canSend && bar.flight, "one send at a time, as the reader's own busy rule")
        bar.press()
        try await F.settle(bar)
        #expect(await sender(bar).calls.map(\.text) == ["once"])
    }

    // MARK: When nothing goes

    @Test func withWritesOffNothingIsSentAndTheBarSaysSoInOneLine() async {
        let (bar, _) = F.bar(sender: nil)
        bar.text = "hello"
        #expect(bar.boxEnabled, "the box stays editable with writes off (slice Q1): the draft is kept and nothing typed is lost")
        #expect(!bar.canSend && bar.disabledReason == "Sending is off in the native reader" && bar.disabledReason == WritesWords.barOff)
        #expect(bar.writesOff && bar.toLine == nil, "the reason takes the place of the To line")
        bar.press()
        #expect(!bar.isHeld && !bar.flight && bar.text == "hello")
    }

    @Test func theTurnOnButtonIsOfferedOnlyWithWritesOffAndSomethingToTurnThemOn() async {
        let (bar, _) = F.bar(sender: nil)
        #expect(!bar.canTurnOn, "no hook, no button")
        var turned = 0
        bar.onTurnOn = { turned += 1 }
        #expect(bar.canTurnOn)
        bar.turnOn()
        #expect(turned == 1)
        bar.sender = FixtureSender()
        #expect(!bar.writesOff && !bar.canTurnOn, "nothing to turn on once there is a sender")
        let (idle, _) = F.bar(sender: nil, entry: nil)
        idle.onTurnOn = {}
        #expect(!idle.canTurnOn, "no conversation: the line says to pick an agent")
    }

    @Test func theDraftSurvivesWritesGoingOffAndOnAndSendReturns() async {
        let (bar, _) = F.bar()
        bar.text = "half a thought"
        let sent = bar.sender
        bar.sender = nil
        #expect(bar.text == "half a thought" && bar.boxEnabled && !bar.canSend)
        bar.text += ", finished while writes were off"
        bar.sender = sent
        #expect(bar.text == "half a thought, finished while writes were off" && bar.canSend && bar.disabledReason == nil)
    }

    @Test func theToLineNamesTheAgentAndItsStateInThePagesWords() async {
        struct Gate: SendGate {
            var state: String?
            func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .ready(SendNames.name(of: entry)) }
            func stateWord(for entry: LiveIndex.Entry) -> String? { state }
        }
        let (bar, _) = F.bar(gate: Gate(state: "working"))
        bar.refresh()
        #expect(bar.paneState == "working" && bar.toLine == "To Atlas \u{00B7} working")
        for (raw, words) in [("blocked", "waiting for you"), ("done", "done"), ("idle", "idle"), ("unknown", "unknown"), ("something else", "unknown")] {
            bar.gate = Gate(state: raw)
            #expect(bar.toLine == "To Atlas \u{00B7} \(words)", "\(raw)")
        }
        bar.gate = OpenSendGate()
        #expect(bar.paneState == nil && bar.toLine == "To Atlas", "a gate that cannot tell leaves the state out")
        bar.text = "x"; bar.sender = nil
        #expect(bar.toLine == nil, "a reason replaces the line")
    }

    @Test func theDocksOwnWordsAreUsedInTheWindowAndWhileTheRequestIsOnItsWay() async throws {
        let (bar, clock) = F.bar()
        #expect(bar.dockSay() == nil)
        bar.text = "hello"
        bar.press()
        #expect(bar.dockSay() == "Sending in 5 s \u{00B7} Undo takes it back", "the page's dock line, not the faded copy's")
        #expect(bar.statusLine()?.say == "Sending in 5 s \u{00B7} nothing has left this app yet", "the faded copy's words stay for slice Q7")
        clock.advance(3)
        #expect(bar.dockSay() == "Sending in 2 s \u{00B7} Undo takes it back")
        clock.advance(2)
        #expect(bar.flight && bar.dockSay() == "To Atlas \u{00B7} sending\u{2026}", "on its way: the page's line with its suffix (this gate cannot tell the state)")
        try await F.settle(bar)
        #expect(bar.dockSay() == nil)
        // The line's parts, as the page writes them.
        #expect(BarLine.to(name: "Atlas", state: "working", sending: true) == "To Atlas \u{00B7} working \u{00B7} sending\u{2026}")
        #expect(BarLine.to(name: "Atlas", state: "idle", photos: 1) == "To Atlas \u{00B7} idle \u{00B7} 1 photo")
        #expect(BarLine.to(name: "Atlas", state: "idle", photos: 3, sending: true) == "To Atlas \u{00B7} idle \u{00B7} 3 photos \u{00B7} sending\u{2026}")
    }

    @Test func aColumnBarFollowsTheReaderBarsSenderThroughOffAndOn() async {
        let (reader, _) = F.bar()
        let (column, _) = F.bar(sender: nil)
        column.followSender(of: reader)
        #expect(column.sender != nil && !column.writesOff)
        reader.sender = nil
        #expect(column.sender == nil && column.writesOff && column.disabledReason == WritesWords.barOff)
        let again = FixtureSender()
        reader.sender = again
        #expect((column.sender as? FixtureSender) === again)
    }

    @Test func aWritesSettingTurnedOffInsideTheWindowSendsNothingAndKeepsTheText() async {
        let (bar, clock) = F.bar()
        bar.text = "hello"
        bar.press()
        bar.sender = nil
        #expect(!bar.isHeld && bar.resultText == WritesWords.heldAndOff, "off wins in the window: it ends at once and says so")
        clock.advance(5)
        #expect(!bar.flight && bar.text == "hello" && bar.resultText == WritesWords.heldAndOff, "nothing leaves and the words stay in the box")
    }

    @Test func aRefusingGateDisablesSendWithItsWords() async {
        struct Blocked: SendGate { func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused("Atlas is waiting at a permission prompt or question. Answer it in Herdr first.") } }
        let (bar, _) = F.bar(gate: Blocked())
        bar.text = "hello"
        #expect(!bar.canSend && bar.disabledReason == "Atlas is at a permission prompt or question. Answer it in Herdr first.")
        bar.press()
        #expect(!bar.isHeld)
        #expect(await sender(bar).calls.isEmpty)
    }

    @Test func theReasonSendIsOffTakesTheStatusLineOnceTheSentLineLeaves() async throws {
        let why = "Atlas is at a permission prompt or question. Answer it in Herdr first."
        struct Blocked: SendGate { func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused("Atlas is waiting at a permission prompt or question. Answer it in Herdr first.") } }
        let (bar, clock) = F.bar()
        let recorder = sender(bar)
        bar.text = "run the tests"
        bar.press()
        bar.gate = Blocked()
        #expect(bar.statusLine()?.stage == .window && bar.visibleReason == nil, "while the message is held here Send is Undo")
        clock.advance(5); try await F.settle(bar)
        let sent = bar.pendingCopies(turns: []).first?.line
        #expect(sent?.stage == .delivered && sent?.actions == [], "the sent copy stays, with no Dismiss for a minute")
        #expect(!bar.canSend && bar.visibleReason == why && bar.dockStatus()?.words.hasPrefix("Sent to ") == true, "the status line says it was sent first")
        clock.advance(MessageBarModel.sentSeconds + 0.1)
        #expect(bar.dockStatus() == DockStatus(words: why, bad: true), "then why Send is off")
        bar.gate = OpenSendGate()
        bar.sender = nil
        #expect(bar.dockStatus() == DockStatus(words: WritesWords.barOff))
        bar.sender = recorder
        bar.dismissResult()
        bar.text = "/clear"
        bar.press()
        bar.gate = Blocked()
        #expect(!bar.commandQuestion.isEmpty && !bar.canSend && bar.visibleReason == why, "a question still open shows the reason, and Confirm is off")
        bar.press()
        #expect(!bar.isHeld && bar.commandOpen == "/clear")
        clock.advance(60)
        #expect(await recorder.calls.map(\.text) == ["run the tests"])
    }

    @Test func theGateWordsFollowHerdrsState() {
        #expect(SendNames.refusal(state: "idle", name: "A") == nil && SendNames.refusal(state: "working", name: "A") == nil && SendNames.refusal(state: "done", name: "A") == nil)
        #expect(SendNames.refusal(state: "blocked", name: "A")?.contains("permission prompt") == true)
        #expect(SendNames.refusal(state: "unknown", name: "A")?.contains("suspended to a shell") == true)
    }

    @Test func anEmptyOrWhitespaceMessageCannotBeSent() {
        let (bar, _) = F.bar()
        bar.text = " \n\t "
        #expect(!bar.canSend)
        bar.press()
        #expect(!bar.isHeld)
    }

    @Test func fourThousandCharactersGoAndOneMoreIsRefusedBeforeAnythingIsHeld() async throws {
        let (bar, clock) = F.bar()
        bar.text = String(repeating: "a", count: 4000)
        #expect(!bar.overLimit)
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(await sender(bar).calls.count == 1)
        bar.text = String(repeating: "a", count: 4001)
        #expect(bar.overLimit)
        bar.press()
        #expect(!bar.isHeld && bar.resultText == "The message is over 4000 characters." && bar.text.count == 4001)
    }

    @Test func aLeadingDashAndControlCharactersAreRefusedBeforeAnythingIsHeld() {
        let (bar, _) = F.bar()
        bar.text = "-x"; bar.press()
        #expect(!bar.isHeld && bar.resultText == "The message cannot start with a dash.")
        bar.text = "a\u{0007}"; bar.press()
        #expect(!bar.isHeld && bar.resultText == "The message contains control characters.")
    }

    // MARK: What came back

    @Test func aRefusalPutsTheTextBackInTheBoxAndNeverLosesIt() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .refused(code: "agent_blocked", message: "The agent is waiting at a permission prompt or question, so nothing was sent. Answer it in Herdr first.") })
        bar.text = "my words"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.text == "my words" && bar.resultText?.hasPrefix("The agent is waiting") == true && !bar.flight)
    }

    @Test func aTextTypedWhileItWasInFlightStaysAndTheFailedWordsJoinTheBatch() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .notSent("Not sent: the reader could not be reached.") })
        bar.text = "first"
        bar.press(); clock.advance(5)
        bar.text = "second"
        try await F.settle(bar)
        let batch = try #require(bar.extensions.compactMap { $0 as? BatchExtension }.first)
        #expect(bar.text == "second" && batch.items == [BatchItem(typed: "first")])
        #expect(bar.resultText == "Not sent: the reader could not be reached.")
    }

    @Test func aPlainSendThatFailsAfterANewPointerDoesNotPutItsWordsUnderThatPointer() async throws {
        for leave in [false, true] {
            let held = HeldSender()
            let (bar, clock) = F.bar(sender: held)
            let pointer = DraftTarget(title: "t", pointer: "p: ")
            bar.text = "first"
            bar.press(); clock.advance(5)
            try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
            bar.point(pointer)
            if leave { bar.setConversation(F.entry(F.other, pane: "Beta")) }
            await held.answer(.notSent("Not sent: the reader could not be reached."))
            try await F.settle(bar)
            bar.setConversation(F.entry())
            let batch = try #require(bar.extensions.compactMap { $0 as? BatchExtension }.first)
            #expect(bar.text.isEmpty && bar.target == pointer, "left the conversation: \(leave)")
            #expect(batch.items == [BatchItem(typed: "first")], "left the conversation: \(leave)")
        }
    }

    @Test func aMessageTheAgentDidNotTakeComesBackWithTheWords() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", delivery: .notDelivered)) })
        bar.text = "lost?"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.text == "lost?" && bar.resultText == "Atlas did not take that message. It is back in your box: check the pane before you send it again.")
    }

    @Test func aDropMeansItMayHaveRunSoTheTextIsShownAndNotPutBack() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .mayHaveRun("No answer from the reader (the connection broke). It may have been done: check before trying again.") })
        bar.text = "maybe sent"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.text.isEmpty && bar.uncertainText == "maybe sent" && bar.resultText?.contains("check before trying again") == true)
        #expect(await sender(bar).calls.count == 1, "never sent again")
    }

    @Test func theReadersDeliveryStatesReachTheStatusLine() async throws {
        for (delivery, stage) in [(SendDelivery.queued, SendStatusLine.Stage.heldByAgent), (.answeredDialog, .answered), (.delivered, .delivered)] {
            let (bar, clock) = F.bar(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", agent: "working", delivery: delivery)) })
            bar.text = "x"; bar.press(); clock.advance(5); try await F.settle(bar)
            #expect(bar.pendingCopies(turns: []).first?.line.stage == stage, "\(delivery)")
        }
    }

    @Test func theCopyIsRedrawnAtTheMinuteAndADismissLeavesNoTimer() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", agent: "working", delivery: .queued)) })
        bar.text = "x"; bar.press(); clock.advance(5); try await F.settle(bar)
        let young = bar.pendingCopies(turns: []).first?.line
        #expect(young?.hint.contains("Press \u{2191} in the pane") == true && young?.actions == [])
        let before = bar.tick
        clock.advance(SendStatus.lateAfter + 1)
        #expect(bar.tick > before, "the view is told to draw the copy again")
        let late = bar.pendingCopies(turns: []).first?.line
        #expect(late?.hint.isEmpty == true && late?.actions == [.dismiss] && clock.pending == 0)
        bar.text = "y"; bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(clock.pending == 1)
        bar.dismissResult()
        #expect(clock.pending == 1, "the faded copy is still young, so it keeps its redraw")
        bar.dismissCopy(2)
        #expect(clock.pending == 0, "a dismissed line and copy leave no timer behind")
        bar.text = "z"; bar.press()
        clock.advance(5); try await F.settle(bar)
        bar.text = "w"; bar.press()
        #expect(clock.pending == 3, "the window, the countdown and one redraw for the copy that is still young")
    }

    @Test func aCommandTheReaderDidNotWatchTheLogForSaysAfterAMinuteThatTheLogDoesNotShowIt() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", agent: "idle")) })
        bar.text = "/compact"
        bar.press(); bar.press(); clock.advance(5); try await F.settle(bar)
        clock.advance(61)
        let line = bar.pendingCopies(turns: []).first?.line
        #expect(line?.stage == .stuck && line?.say.hasSuffix("not in the log yet; check the pane \u{00B7} too late to undo here") == true && line?.actions == [.dismiss])
    }

    @Test func everyNewPointerIsFoldedAgain() {
        let (bar, _) = F.bar()
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        bar.pointerOpen = true
        #expect(bar.point(DraftTarget(title: "t", pointer: "p: ")) && !bar.pointerOpen)
    }

    @Test func aNewPointerPutsTheLastLineAndAPassingNoticeAway() {
        let (bar, _) = F.bar()
        let pointer = DraftTarget(title: "t", pointer: "p: ")
        bar.text = "x"; bar.press(); bar.undo()
        #expect(bar.result == .undone)
        bar.point(pointer)
        #expect(bar.result == nil && bar.dockStatus() == nil)
        bar.text = ""
        bar.notify("Added 1 photo.")
        bar.point(pointer)
        #expect(bar.dockStatus() == nil)
    }

    @Test func typingPutsAPassingNoticeAway() {
        let (bar, _) = F.bar()
        bar.notify("Copied.")
        #expect(bar.dockStatus()?.words == "Copied.")
        bar.text = "a"
        #expect(bar.dockStatus() == nil)
    }

    @Test func aFailureDoesNotComeBackOnceAnAddsLineHasGone() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .notSent("Not sent: the reader could not be reached.") })
        bar.text = "go"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.dockStatus()?.words == "Not sent: the reader could not be reached.")
        #expect(bar.handle(.addEnter) && bar.dockStatus()?.words == "Added to the batch (1). Send sends them all.")
        clock.advance(4.1)
        #expect(bar.dockStatus() == nil)
    }

    @Test func anUncertainSendSurvivesANewPointer() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .mayHaveRun("No answer.") })
        bar.text = "maybe"
        bar.press(); clock.advance(5); try await F.settle(bar)
        bar.notify("Copied.")
        clock.advance(4.1)
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        #expect(bar.uncertainText == "maybe" && bar.dockStatus()?.words == "No answer. Your message is below: copy it before you try again.")
    }

    @Test func aNoticeWrittenDuringASendDoesNotHideAFailureOnItsOwnScreen() async throws {
        for left in [false, true] {
            let held = HeldSender()
            let (bar, clock) = F.bar(sender: held)
            bar.text = "go"
            bar.press(); clock.advance(5)
            try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
            if left { bar.setConversation(F.entry(F.other, pane: "Beta")) }
            bar.notify("Copied.")
            await held.answer(.notSent("Not sent: the reader could not be reached."))
            try await F.settle(bar)
            #expect(bar.dockStatus()?.words == (left ? "Copied." : "Not sent: the reader could not be reached."), "left the conversation: \(left)")
        }
    }

    @Test func aNoticeWrittenInTheWindowDoesNotHideTheUndo() {
        let (bar, _) = F.bar()
        bar.text = "go"
        bar.press()
        bar.notify("Copied.")
        bar.undo()
        #expect(bar.dockStatus()?.words == "Undone: it was never sent. Your message is still in the box.")
    }

    // MARK: Commands

    @Test func aCommandAsksFirstThenGoesAloneWithoutThePointer() async throws {
        let (bar, clock) = F.bar()
        bar.point(DraftTarget(title: "Reply to Atlas", pointer: "Re your reply at 14:02 (\"x\"): "))
        bar.text = "/clear"
        bar.press()
        #expect(!bar.isHeld && bar.commandOpen == "/clear" && bar.commandQuestion.hasPrefix("Send /clear to Atlas? It starts that session over."))
        bar.press()
        #expect(bar.isHeld)
        clock.advance(5); try await F.settle(bar)
        #expect(await sender(bar).calls.map(\.text) == ["/clear"])
    }

    @Test func keepClosesTheQuestionAndSendsNothing() async {
        let (bar, clock) = F.bar()
        bar.text = "/compact"
        bar.press(); bar.keepCommand()
        #expect(bar.commandOpen.isEmpty)
        bar.press()
        #expect(!bar.isHeld, "the question opens again")
        clock.advance(60)
        #expect(await sender(bar).calls.isEmpty)
    }

    // MARK: Pointers

    @Test func aReplyPutsTheExactPointerOnTheChipAndTheSentTextIsPointerThenWords() async throws {
        let (bar, clock) = F.bar()
        let turn = Turn(uid: "t1", at: 1_797_343_000, message: "m", reply: "## Plan\nWe ship.", replyAt: 1_797_343_320)
        #expect(bar.pointAtReply(turn: turn, passage: "We ship."))
        #expect(bar.target?.title.hasPrefix("Reply to Atlas \u{00B7} ") == true && bar.target?.passage == "We ship.")
        let pointer = BarPointer.reply(at: 1_797_343_320, reply: turn.reply, passage: "We ship.")
        #expect(bar.target?.pointer == pointer)
        bar.text = "Yes, go."
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(await sender(bar).calls.map(\.text) == [pointer + "Yes, go."])
        #expect(bar.target == nil, "the pointer goes with the message")
    }

    @Test func aStepIsPointedAtWithItsKindTimeAndSummary() {
        let (bar, _) = F.bar()
        let step = TurnStep(kind: "ran", summary: "swift test --filter X", at: 1_797_343_320)
        let turn = Turn(uid: "t1", at: 1_797_343_000, steps: [step])
        #expect(bar.pointAtStep(turn: turn, index: 0))
        #expect(bar.target?.pointer == BarPointer.step(at: 1_797_343_320, kind: "Ran", summary: "swift test --filter X"))
        #expect(bar.target?.title.hasPrefix("About a step \u{00B7} Atlas \u{00B7} ") == true)
        #expect(!bar.pointAtStep(turn: turn, index: 3))
    }

    @Test func aPointerKeepsWhatIsTypedAndCanBeDropped() {
        let (bar, _) = F.bar()
        bar.text = "half a thought"
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        #expect(bar.text == "half a thought" && bar.focusToken == 1)
        bar.dropPointer()
        #expect(bar.target == nil && bar.text == "half a thought")
    }

    @Test func aPointerIsRefusedWhileAMessageIsInItsWindow() {
        let (bar, _) = F.bar()
        bar.text = "held"
        bar.press()
        #expect(!bar.point(DraftTarget(title: "t", pointer: "p: ")) && bar.target == nil)
        #expect(bar.resultText == "The message is in its Undo window. Undo it first, or wait a moment.")
    }

    @Test func escapeTakesBackAHeldMessageElseClosesTheQuestionElseDropsThePointer() async {
        let (bar, clock) = F.bar()
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        bar.text = "x"; bar.press()
        #expect(bar.handle(.escape) && !bar.isHeld && bar.target != nil)
        bar.text = "/exit"; bar.press()
        #expect(bar.commandOpen == "/exit" && bar.handle(.escape) && bar.commandOpen.isEmpty)
        #expect(bar.handle(.escape) && bar.target == nil)
        #expect(!bar.handle(.escape), "nothing to escape: the key goes on")
        clock.advance(60)
        #expect(await sender(bar).calls.isEmpty)
    }

    @Test func enterSendsAndShiftEnterIsANewLine() {
        let (bar, _) = F.bar()
        bar.text = "hi"
        #expect(!bar.handle(.shiftEnter) && !bar.isHeld)
        #expect(bar.handle(.enter) && bar.isHeld)
    }

    // MARK: Drafts and conversations

    @Test func theDraftSurvivesASwitchAwayAndBackAndAChangedSessionId() {
        let (bar, _) = F.bar()
        bar.text = "unsent words"
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        #expect(bar.text.isEmpty && bar.target == nil)
        bar.text = "beta words"
        bar.setConversation(F.entry())
        #expect(bar.text == "unsent words" && bar.target?.title == "t")
        // /clear: the conversation's newest id changes and the draft goes with it.
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.text == "unsent words" && bar.conversation == cleared)
        bar.setConversation(nil)
        #expect(bar.text.isEmpty && !bar.boxEnabled)
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.text == "unsent words")
    }

    @Test func aMessageHeldWhileSwitchingBelongsToItsConversationAndBlocksSendInTheOther() async throws {
        let (bar, clock) = F.bar()
        bar.text = "for atlas"
        bar.press()
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        #expect(!bar.heldHere && bar.isHeld && bar.disabledReason == "Send is back when Atlas's Undo window ends." && bar.statusLine() == nil)
        bar.text = "for beta"
        #expect(!bar.canSend)
        clock.advance(5); try await F.settle(bar)
        #expect(await sender(bar).calls == [FixtureSender.Call(session: F.conv, text: "for atlas", images: [])], "it went to the conversation it was typed in")
        #expect(bar.text == "for beta" && bar.canSend)
        bar.setConversation(F.entry())
        #expect(bar.text.isEmpty, "the sent words left its draft")
    }

    @Test func aRefusalForAConversationYouLeftComesBackAsItsDraft() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .refused(code: "no_pane", message: "No live Herdr pane is running that session, so nothing was sent.") })
        bar.text = "for atlas"
        bar.press(); clock.advance(5)
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        try await F.settle(bar)
        #expect(bar.text.isEmpty)
        bar.setConversation(F.entry())
        #expect(bar.text == "for atlas")
    }

    @Test func theCountdownRunsOnTheClockAndStops() {
        let (bar, clock) = F.bar()
        bar.text = "x"; bar.press()
        let t0 = bar.tick
        clock.advance(1.1)
        #expect(bar.tick > t0 && bar.statusLine()?.say == "Sending in 4 s \u{00B7} nothing has left this app yet")
        clock.advance(10)
        #expect(clock.pending == 0, "no timer is left behind")
    }

    // MARK: A /clear changes the conversation's newest session id

    @Test func anIdChangeInsideTheWindowStillClearsTheBoxOnceAndSendsOnce() async throws {
        let (bar, clock) = F.bar()
        bar.text = "held words"
        bar.press()
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.heldHere, "it is the same conversation under a newer id")
        clock.advance(5); try await F.settle(bar)
        let sentCount = await sender(bar).calls.count
        #expect(bar.text.isEmpty && sentCount == 1)
        bar.press()
        #expect(!bar.isHeld, "nothing is left in the box to send again")
    }

    @Test func anIdChangeInFlightStillShowsTheAnswerAndPutsARefusalBackUnderTheNewId() async throws {
        let held = HeldSender()
        let (bar, clock) = F.bar(sender: held)
        bar.text = "in flight"
        bar.press(); clock.advance(5)
        try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        await held.answer(.refused(code: "no_pane", message: "No live Herdr pane is running that session, so nothing was sent."))
        try await F.settle(bar)
        #expect(bar.text == "in flight" && bar.resultText?.hasPrefix("No live Herdr pane") == true)
    }

    @Test func aDraftLeftBeforeAClearWhileTheBoxWasElsewhereComesBackUnderTheNewestId() {
        let (bar, _) = F.bar()
        bar.text = "half a thought"
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(nil)
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.text == "half a thought" && bar.conversation == cleared)
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.text == "half a thought", "kept under the newest id")
    }

    @Test func aDraftLeftBeforeAClearAndARestartComesBackUnderTheNewestId() {
        let storage = MemoryDraftStorage()
        let (first, _) = F.bar(storage: storage)
        first.text = "before the restart"
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        let (second, _) = F.bar(storage: storage, entry: F.entry(cleared, ids: [F.conv, cleared]))
        #expect(second.text == "before the restart")
    }

    @Test func aMessageHeldWhenItsConversationIsClearedWhileTheBoxIsElsewhereStaysLockedAndGoesOnce() async throws {
        let (bar, clock) = F.bar()
        bar.text = "held words"
        bar.press()
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.heldHere && !bar.boxEnabled && bar.text == "held words" && bar.statusLine()?.stage == .window)
        clock.advance(5); try await F.settle(bar)
        let calls = await sender(bar).calls.count
        #expect(bar.text.isEmpty && calls == 1)
        bar.press()
        #expect(!bar.isHeld, "nothing is left in the box to send again")
    }

    @Test func anAnswerForAConversationClearedWhileTheBoxWasElsewhereShowsUnderTheNewestId() async throws {
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        let refusal = SendOutcome.refused(code: "no_pane", message: "No live Herdr pane is running that session, so nothing was sent.")
        for answerFirst in [false, true] {
            let held = HeldSender()
            let (bar, clock) = F.bar(sender: held)
            bar.text = "in flight"
            bar.press(); clock.advance(5)
            try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
            bar.setConversation(F.entry(F.other, pane: "Beta"))
            if answerFirst { await held.answer(refusal); try await F.settle(bar) }
            bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
            if !answerFirst {
                #expect(bar.pendingCopies(turns: []).map(\.line.stage) == [.flying])
                await held.answer(refusal); try await F.settle(bar)
            }
            #expect(bar.text == "in flight" && bar.resultText?.hasPrefix("No live Herdr pane") == true, "answered \(answerFirst ? "before" : "after") the return")
        }
    }

    @Test func escapeLeavesAMessageHeldForAnotherConversationAlone() {
        let (bar, _) = F.bar()
        bar.text = "for atlas"; bar.press()
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        #expect(bar.target == nil, "refused while a message is held")
        #expect(!bar.handle(.escape) && bar.isHeld)
    }

    @Test func aQuestionACommandAskedClosesWhenTheWordsChange() {
        let (bar, _) = F.bar()
        bar.text = "/clear"; bar.press()
        #expect(bar.commandOpen == "/clear")
        bar.text = "/clear now"
        #expect(bar.commandOpen.isEmpty)
        bar.text = "/clear"
        bar.press()
        #expect(!bar.isHeld && bar.commandOpen == "/clear", "the same words asked again, not sent")
    }
}

/// A sender that holds its answer until the test gives it, so a test can change something while a request is in flight. No thread is blocked.
actor HeldSender: ReaderSending {
    private var continuation: CheckedContinuation<SendOutcome, Never>?
    var isWaiting: Bool { continuation != nil }
    func send(session: String, text: String, images: [String]) async -> SendOutcome {
        await withCheckedContinuation { continuation = $0 }
    }
    func answer(_ outcome: SendOutcome) { continuation?.resume(returning: outcome); continuation = nil }
}
