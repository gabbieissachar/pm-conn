import Testing
import Foundation
@testable import ConnReader

/// The faded copy of a sent message (ROADMAP N174) and the status line beside it. The matching cases are the page's own (`sentmatch.test.js`),
/// on the same invented words.
@MainActor @Suite("Message bar: the faded copy of a sent message") struct SentCopyTests {
    typealias F = BarFixtures

    static let logged = "Tr\u{1EA3} l\u{1EDD}i: 1. m\u{00E3} m\u{1EDB}i trong d\u{1EF1} \u{00E1}n, 2. ch\u{01B0}a c\u{00F3} thay \u{0111}\u{1ED5}i n\u{00E0}o, 3. s\u{1EBD} g\u{1EED}i sau, v\u{00E0} t\u{00F4}i s\u{1EBD} g\u{1EED}i th\u{00EA}m chi ti\u{1EBF}t v\u{00E0}o chi\u{1EC1}u nay"
    static let sentAt: Double = 1000

    func absorbed(_ words: String, at: Double = SentCopyTests.sentAt + 8, source: String = "captain") -> Turn { Turn(uid: "t", at: at, message: words, source: source) }
    func landed(_ typed: String, _ turns: [Turn]) -> Bool { SentMatch.landed(text: typed, at: Self.sentAt, in: turns) }

    // MARK: Matching

    @Test func theRewriteTheLogAppliesDoesNotKeepACopyStuck() {
        let logged = Self.logged
        let variants: [(String, String)] = [
            ("decomposed", logged.decomposedStringWithCanonicalMapping),
            ("a zero-width space", logged.replacingOccurrences(of: "m\u{00E3} m", with: "m\u{00E3}\u{200B} m")),
            ("a soft hyphen", logged.replacingOccurrences(of: "trong", with: "tr\u{00AD}ong")),
            ("a byte order mark", "\u{FEFF}" + logged),
            ("a word joiner", logged.replacingOccurrences(of: "thay", with: "th\u{2060}ay")),
            ("a no-break space", logged.replacingOccurrences(of: "2. ch", with: "2.\u{00A0}ch")),
            ("CRLF and a doubled space", logged.replacingOccurrences(of: ", 2.", with: ",\r\n2.").replacingOccurrences(of: "3. s", with: "3.  s")),
            ("a difference after character 80", logged.replacingOccurrences(of: "chi\u{1EC1}u nay", with: "chi\u{1EC1}u mai")),
            ("pasted-text tags", "<pasted_content id=\"1\">" + logged + "</pasted_content>"),
        ]
        for (name, typed) in variants { #expect(landed(typed, [absorbed(logged)]), "\(name)") }
    }

    @Test func anotherMessageAnOlderOneAndAnotherPersonsDoNotClearIt() {
        let logged = Self.logged
        #expect(!landed(logged, [absorbed("Something else entirely")]))
        #expect(!landed(logged, [absorbed(logged, at: Self.sentAt - 60)]), "sent before this one")
        #expect(!landed(logged, [absorbed(logged, source: "agent")]))
        #expect(!landed(logged, [absorbed("Ch\u{00E0}o. " + logged)]))
        #expect(!landed(logged, []))
    }

    @Test func aCommandLandsByItsTimeAlone() {
        #expect(landed("/compact", [absorbed("<command-name>/compact</command-name>")]))
        #expect(!landed("/compact", [absorbed("anything", at: Self.sentAt - 60)]))
    }

    // MARK: The copies the bar keeps

    @Test func theCopyShowsFromThePressAndGoesWhenTheConversationHoldsTheMessage() async throws {
        let (bar, clock) = F.bar()
        bar.text = "run the tests"
        bar.press()
        var copies = bar.pendingCopies(turns: [])
        #expect(copies.map(\.id) == [PendingCopy.held] && copies.first?.text == "run the tests" && copies.first?.strength == 1)
        #expect(copies.first?.line.actions == [.undo, .now] && copies.first?.pointed == false)
        clock.advance(5); try await F.settle(bar)
        copies = bar.pendingCopies(turns: [])
        #expect(copies.map(\.id) == [1] && copies.first?.line.say.hasSuffix("fixture agent has it \u{00B7} too late to undo here") == true)
        #expect(copies.first?.strength == 0.6)
        let turn = Turn(uid: "n", at: clock.now() + 3, message: "run the tests", source: "captain")
        #expect(bar.pendingCopies(turns: [turn]).isEmpty)
        #expect(bar.pendingCopies(turns: []).isEmpty, "a copy the conversation held is gone for good")
    }

    @Test func aMessageOnItsWayHasACopyAndTheStatusLineSaysWhoItGoesTo() async throws {
        let held = HeldSender()
        let (bar, clock) = F.bar(sender: held)
        bar.point(DraftTarget(title: "t", pointer: "p: "))
        bar.text = "go"
        bar.press(); clock.advance(5)
        try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
        let copies = bar.pendingCopies(turns: [])
        #expect(copies.map(\.id) == [PendingCopy.flying] && copies.first?.line.stage == .flying && copies.first?.text == "p: go" && copies.first?.pointed == true)
        #expect(bar.dockStatus()?.words == "To Atlas \u{00B7} sending\u{2026}")
        await held.answer(.notSent("Not sent: the reader could not be reached.")); try await F.settle(bar)
        #expect(bar.pendingCopies(turns: []).isEmpty, "a message that did not go has no copy")
        #expect(bar.dockStatus() == DockStatus(words: "Not sent: the reader could not be reached.", bad: true))
    }

    @Test func aCopyIsDismissedAndAnotherConversationNeverShowsIt() async throws {
        let (bar, clock) = F.bar()
        bar.text = "one"
        bar.press(); clock.advance(5); try await F.settle(bar)
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        #expect(bar.pendingCopies(turns: []).isEmpty)
        bar.setConversation(F.entry())
        #expect(bar.pendingCopies(turns: []).map(\.id) == [1])
        bar.dismissCopy(1)
        #expect(bar.pendingCopies(turns: []).isEmpty)
    }

    @Test func aCopyTheReaderDidNotReadInTheLogOffersDismissAfterAMinute() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", agent: "idle")) })
        bar.text = "are you there"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.pendingCopies(turns: []).first?.line.actions == [])
        clock.advance(SendStatus.lateAfter + 1)
        let late = bar.pendingCopies(turns: []).first
        #expect(late?.line.stage == .stuck && late?.line.actions == [.dismiss])
        bar.dismissCopy(1)
        #expect(bar.pendingCopies(turns: []).isEmpty)
    }

    @Test func theCopyShowsWhatTheReaderTypedWhenItSaysSo() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .sent(SentInfo(label: "Atlas", delivery: .delivered, text: "look /tmp/photo.png")) })
        bar.text = "look"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.pendingCopies(turns: []).first?.text == "look /tmp/photo.png")
    }

    @Test func twoSentMessagesWaitInOrderAndEachGoesWhenItsOwnTurnArrives() async throws {
        let (bar, clock) = F.bar()
        bar.text = "first"
        bar.press(); clock.advance(5); try await F.settle(bar)
        bar.text = "second"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.pendingCopies(turns: []).map(\.text) == ["first", "second"])
        let turn = Turn(uid: "n", at: clock.now() + 3, message: "second", source: "captain")
        #expect(bar.pendingCopies(turns: [turn]).map(\.text) == ["first"])
    }

    @Test func aCopyFollowsItsConversationToTheNewIdAfterAClear() async throws {
        let (bar, clock) = F.bar()
        bar.text = "before the clear"
        bar.press(); clock.advance(5); try await F.settle(bar)
        let cleared = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        bar.setConversation(F.entry(cleared, ids: [F.conv, cleared]))
        #expect(bar.pendingCopies(turns: []).map(\.text) == ["before the clear"])
    }

    @Test func aMessageThatMayHaveGoneKeepsNoCopy() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .mayHaveRun("No answer from the reader (the connection broke). It may have been done: check before trying again.") })
        bar.text = "maybe"
        bar.press(); clock.advance(5); try await F.settle(bar)
        #expect(bar.pendingCopies(turns: []).isEmpty && bar.uncertainText == "maybe")
        #expect(bar.dockStatus()?.bad == true)
    }

    @Test func aCopySaysHowManyPhotosGoWithTheWords() {
        #expect(PendingCopy.words(of: OutgoingMessage(text: "look", photoCount: 2)) == "look\n\n+ 2 photos")
        #expect(PendingCopy.words(of: OutgoingMessage(text: "", images: ["p1.png"])) == "+ 1 photo")
    }

    // MARK: The status line

    @Test func theLineCountsTheWindowThenSaysItWasSentAndThenLeaves() async throws {
        let (bar, clock) = F.bar()
        bar.text = "hello"
        bar.press()
        #expect(bar.dockStatus()?.words == "Sending in 5 s \u{00B7} Undo takes it back")
        clock.advance(5); try await F.settle(bar)
        let said = bar.dockStatus()?.words ?? ""
        #expect(said.hasPrefix("Sent to fixture agent at ") && said.hasSuffix("."))
        clock.advance(MessageBarModel.sentSeconds + 0.1)
        #expect(bar.dockStatus() == nil)
    }

    @Test func undoneSaysSoForSixSecondsAndTypingPutsItAway() {
        let (bar, clock) = F.bar()
        bar.text = "hello"
        bar.press(); bar.undo()
        #expect(bar.dockStatus()?.words == "Undone: it was never sent. Your message is still in the box.")
        clock.advance(MessageBarModel.undoneSeconds + 0.1)
        #expect(bar.dockStatus() == nil)
        bar.press(); bar.undo()
        bar.text = "hello!"
        #expect(bar.dockStatus() == nil)
    }

    // MARK: Keys and the chip

    @Test func enterInTheWindowSendsNow() async throws {
        let (bar, _) = F.bar()
        bar.text = "now"
        #expect(bar.handle(.enter) && bar.isHeld)
        #expect(bar.handle(.enter))
        try await F.settle(bar)
        #expect(await (bar.sender as! FixtureSender).calls.map(\.text) == ["now"])
    }

    @Test func removingThePassageKeepsThePointerToTheReply() {
        let (bar, _) = F.bar()
        bar.point(DraftTarget(title: "t", pointer: "Re your reply (\"x\"), the part \"y\": ", passage: "y", bare: "Re your reply (\"x\"): "))
        bar.dropPassage()
        #expect(bar.target?.passage == "" && bar.target?.pointer == "Re your reply (\"x\"): ")
    }
}
