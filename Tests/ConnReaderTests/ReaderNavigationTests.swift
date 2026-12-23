import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// The header's picker, count line, star and jumps on the reader's model (slice C2): made-up conversations in a temporary folder, a stand-in writer that
/// records what it was asked and answers as the test says, and no network.
@Suite("Native reader: the header's model", .serialized) @MainActor struct ReaderNavigationTests {
    typealias FX = FakeReaderData
    func folder(_ convs: [FX.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-nav-\(UUID().uuidString)")
        try FX.write(convs, to: dir)
        return dir
    }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func uid(_ n: Int, _ id: String = FX.navigationSession) -> String { FX.uid(id, n) }

    func open(_ convs: [FX.Conversation] = FX.navigationPickerConversations(), session: String = FX.navigationSession, writer: ReaderWriter? = FixtureReaderWriter()) async throws -> ReaderModel {
        let m = ReaderModel(source: FolderReaderSource(folder: try folder(convs)), cacheDir: nil)
        m.writer = writer
        sized(m)
        m.show(session: session)
        try await until { m.phase == .ready && m.whole && m.session == session }
        m.controller.settle()
        return m
    }

    /// A text view with a window's worth of room, so the viewport has a height and a jump has somewhere to scroll to (the model is not in a window here).
    func sized(_ m: ReaderModel) {
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
    }

    /// A turn is at the top: within the height of a line or two of where a jump leaves it. (A text nobody sees has estimated heights until each turn is laid
    /// out, so this is not the 6 points the Mac check holds a real window to; turns here are about 700 points tall.)
    func near(_ c: ReaderController, _ uid: String) -> Bool { abs((c.turnTop(uid: uid) ?? 9999) - 8) < 120 }

    // MARK: Keys and the New reply pill (slice Q5)

    @Test func theKeysAreThePagesAndOnlyBareOnes() {
        #expect(JumpRules.action(forKey: "j") == .jump(.nextMine))
        #expect(JumpRules.action(forKey: "q") == .nextQueued)
        #expect(JumpRules.action(forKey: "/") == .search)
        #expect(JumpRules.action(forKey: "w") == .wakes, "w shows or folds the wake-ups (slice Q6)")
        for other in ["W", "Q", "?", "", "//"] { #expect(JumpRules.action(forKey: other) == nil, "\(other)") }
        #expect(JumpRules.isBare(key: "q", command: false, option: false, control: false, shift: false))
        #expect(JumpRules.isBare(key: "/", command: false, option: false, control: false, shift: true))
        #expect(!JumpRules.isBare(key: "q", command: false, option: false, control: false, shift: true))
        #expect(!JumpRules.isBare(key: "/", command: true, option: false, control: false, shift: false))
    }

    @Test func thePillShowsForWhatLandsAwayFromTheEnd() {
        let before = NewReplyRules.mark(turns: 3, lastReplyWords: 5)
        #expect(NewReplyRules.shows(before: before, after: NewReplyRules.mark(turns: 4, lastReplyWords: 1), wasAtEnd: false, isAtEnd: false))
        #expect(NewReplyRules.shows(before: before, after: NewReplyRules.mark(turns: 3, lastReplyWords: 9), wasAtEnd: false, isAtEnd: false))
        #expect(!NewReplyRules.shows(before: before, after: before, wasAtEnd: false, isAtEnd: false))
        #expect(!NewReplyRules.shows(before: before, after: NewReplyRules.mark(turns: 4, lastReplyWords: 1), wasAtEnd: true, isAtEnd: true))
        #expect(!NewReplyRules.shows(before: before, after: NewReplyRules.mark(turns: 4, lastReplyWords: 1), wasAtEnd: false, isAtEnd: true))
    }

    #if os(macOS)
    @Test func aReplyThatLandsWhileScrolledUpShowsThePillUntilTheEndIsOnScreen() async throws {
        let m = try await open([FX.navigationConversation()])
        let uids = m.controller.uids
        m.controller.scrollToTurn(uid: uids[5])
        #expect(!m.controller.followsEnd && !m.newReply)
        var ex = FX.navigationExchanges()
        ex[ex.count - 1]["reply"] = "A reply that grew while the window was further up, with more words than it had."
        ex[ex.count - 1]["reply_words"] = 999
        await m.apply(try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": FX.navigationSession, "exchanges": ex])))
        #expect(m.newReply)
        m.showLatest()
        #expect(!m.newReply)
        m.controller.scrollToTurn(uid: uids[5])
        ex[ex.count - 1]["reply_words"] = 1000
        ex[ex.count - 1]["reply"] = "It grew again."
        await m.apply(try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": FX.navigationSession, "exchanges": ex])))
        #expect(m.newReply)
        m.controller.scrollToBottom()
        #expect(!m.newReply)
    }
    #endif

    // MARK: Count line

    @Test func theCountLineIsTheWholeConversationsAndOnlyTheTotalWhileTheRestBuilds() async throws {
        let dir = try folder([FX.navigationConversation()])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.newestCount = 3
        sized(m)
        var mid: [TurnCounts?] = []
        m.afterBuild = { mid.append(m.turnCounts) }
        m.show(session: FX.navigationSession)
        try await until { m.phase == .ready && m.whole }
        #expect(mid == [TurnCounts(fromYou: 10, fromFirstmate: 10, fromOtherSessions: 5, wakeUps: 15, needYou: 3)], "every turn is decoded before the rest is put in the text, so the counts are whole then")
        // The newest turns alone (the first paint, while the whole file is still read) would count wrong: only the total shows.
        m.noteCounts([Turn(uid: "x", source: "captain")], complete: false)
        #expect(m.turnCounts == nil && m.countLine == "40 turns")
        m.noteCounts(FX.navigationExchanges().map { try! LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [$0]])).turns[0] }, complete: true)
        #expect(m.turnCounts == TurnCounts(fromYou: 10, fromFirstmate: 10, fromOtherSessions: 5, wakeUps: 15, needYou: 3))
        #expect(m.countLine == "40 turns \u{00B7} 10 from you \u{00B7} 10 from Firstmate \u{00B7} 5 from other sessions \u{00B7} 15 wake-ups folded \u{00B7} 3 need you")
    }

    @Test func aLiveTurnThatSettlesAnAskChangesTheCountLine() async throws {
        let m = try await open([FX.navigationConversation()])
        #expect(m.turnCounts?.needYou == 3)
        var ex = FX.navigationExchanges()
        ex[9]["ask_state"] = "settled"
        await m.apply(try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": FX.navigationSession, "exchanges": ex])))
        #expect(m.turnCounts?.needYou == 2 && m.countLine.hasSuffix("2 need you"))
    }

    // MARK: Picker

    @Test func thePickerListsTheIndexInThePagesOrderAndAChoiceShowsThatConversation() async throws {
        let m = try await open()
        m.setStarred([FX.navigationStarred])
        m.statusText = { $0.id == FX.navigationLive || $0.id == FX.navigationGone ? "working" : nil }
        let s = m.pickerSections
        #expect(s.map(\.part) == [.starred, .running, .closed])
        #expect(s[0].rows.map(\.id) == [FX.navigationStarred])
        // Running, newest first: the live pane (newest), the twins (the second, newer one first), and the main one's older turns last.
        #expect(s[1].rows.map(\.id) == [FX.navigationLive, FX.navigationTwin, FX.navigationSession])
        // Closed: the pane that closed (the reader keeps its label, `live: false`) is newer than the conversation never seen in a pane; neither is asked for a state.
        #expect(s[2].rows.map(\.id) == [FX.navigationGone, FX.navigationClosed])
        #expect(s[2].rows[0].text == "worker-gamma \u{00B7} 3 turns" && s[2].rows[1].text.hasPrefix("00000000 \u{00B7} 5 turns"))
        #expect(s[1].rows[0].text == "working \u{00B7} worker-alpha \u{00B7} 12 turns \u{00B7} 2 need you")
        #expect(s[1].rows[1].text.hasPrefix("fm-navigation \u{00B7} 00000000 \u{00B7}") && s[1].rows[2].text.hasPrefix("fm-navigation \u{00B7} 00000000 \u{00B7}"), "the twins carry the start of their ids")
        #expect(s[1].rows[2].checked && !s[1].rows[1].checked, "the one on screen is checked")
        m.choose(conversation: FX.navigationLive)
        try await until { m.phase == .ready && m.whole && m.session == FX.navigationLive }
        #expect(m.session == FX.navigationLive && m.title == FX.navigationLiveLabel && m.turnCount == 12)
        // A conversation the index dropped while the menu was open changes nothing.
        m.choose(conversation: "gone")
        #expect(m.session == FX.navigationLive)
    }

    @Test func aSecondPressWithTheWindowWhereTheFirstLeftItGoesPastTheTurnAndSoNeverSticks() async throws {
        // Four turns in one screen: turn 2 is yours and cannot be brought to the top (the end of the text stops the window short).
        let id = "short-one"
        var ex = FX.exchanges(id: id, turns: 4, seed: 6).enumerated().map { (n, e) -> [String: Any] in
            var e = e
            e["source"] = n % 2 == 0 ? "captain" : "firstmate"; e["reply"] = n == 0 ? FX.para(60, "long") : "ok"; e["reply_words"] = n == 0 ? 60 : 1
            e["verdict"] = "no-action"; e["ask_state"] = nil; e["steps"] = []; e["tools"] = 0; e["narration"] = []
            return e
        }
        ex[2]["input"] = "short"
        let m = try await open([.init(id: id, pane: "Short", exchanges: ex)], session: id)
        let c = m.controller
        c.scrollToTurn(uid: uid(0, id)); c.settle()
        m.jump(.nextMine); c.settle()
        #expect(m.jumpNotice == nil, "the first press goes toward turn 2 as far as the window can")
        let y = c.scrollY
        m.jump(.nextMine)
        #expect(m.jumpNotice == "Nothing later from you" && c.scrollY == y, "the second press, the window not moved, finds nothing beyond turn 2 instead of choosing it again")
    }

    @Test func aModelThatWasGivenNoStatusWordsListsNone() async throws {
        let m = try await open()
        #expect(m.pickerSections.flatMap(\.rows).allSatisfy { !$0.text.contains("working") })
        #expect(m.hasPicker, "a header has a picker unless the app says it has none (a Watch column)")
    }

    // MARK: Star

    @Test func theStarPostsTheRightBodyAndTheReadersOwnAnswerBecomesTheList() async throws {
        let w = FixtureReaderWriter { _, body in
            let stars: [[String: Any]] = [["conv": "elder", "starred": 5.0], ["conv": body["conv"] as? String ?? "", "starred": 9.0]]
            return ReaderReply(status: 200, body: try JSONSerialization.data(withJSONObject: ["status": "ok", "rev": 2, "stars": stars]))
        }
        let m = try await open(writer: w)
        #expect(m.canStar && m.starDisabledReason == nil && !m.isStarred)
        await m.toggleStar()
        let first = await w.calls
        #expect(first.count == 1 && first[0].route == "stars" && (first[0].json as? [String: String]) == ["op": "star", "conv": FX.navigationSession])
        #expect(m.starredConversations == [FX.navigationSession, "elder"], "the newest star leads")
        #expect(m.isStarred)
    }

    @Test func anAnswerWithNoListIsAppliedAndAnUnstarGoesByTheIdTheStarHolds() async throws {
        // The conversation was starred before a /clear moved it: the star holds the older id.
        let dir = try folder(FX.navigationPickerConversations())
        let index = dir.appendingPathComponent("index.json")
        var root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        var list = try #require(root["conversations"] as? [[String: Any]])
        for i in list.indices where list[i]["id"] as? String == FX.navigationSession { list[i]["ids"] = [FX.navigationSession, "older-id"] }
        root["conversations"] = list
        try JSONSerialization.data(withJSONObject: root).write(to: index)
        let w = FixtureReaderWriter()
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.writer = w
        m.setStarred(["older-id", "other"])
        m.show(session: FX.navigationSession)
        try await until { m.phase == .ready && m.whole }
        #expect(m.isStarred, "a star under an older id names the conversation")
        await m.toggleStar()
        let body = (await w.calls).last?.json as? [String: String]
        #expect(body == ["op": "unstar", "conv": "older-id"])
        #expect(!m.isStarred && m.starredConversations == ["other"])
        await m.toggleStar()
        #expect(((await w.calls).last?.json as? [String: String]) == ["op": "star", "conv": FX.navigationSession])
        #expect(m.starredConversations == [FX.navigationSession, "other"] && m.isStarred)
    }

    @Test func withWritesOffTheStarIsDisabledWithAReasonAndPostsNothing() async throws {
        let w = FixtureReaderWriter()
        let m = try await open(writer: nil)
        #expect(!m.canStar && m.starDisabledReason == WritesWords.controlOff)
        await m.toggleStar()
        #expect(!m.isStarred && m.jumpNotice == nil)
        #expect((await w.calls).isEmpty, "a writer of another model is not this one's")
        // With no conversation there is nothing to star.
        let blank = ReaderModel(source: FolderReaderSource(folder: try folder([])), cacheDir: nil)
        blank.writer = w
        #expect(!blank.canStar && blank.starDisabledReason == "There is no conversation to star.")
        await blank.toggleStar()
        #expect((await w.calls).isEmpty)
    }

    @Test func aStarTheReaderRefusesIsNotChangedAndSaysWhy() async throws {
        let w = FixtureReaderWriter { _, _ in throw ReaderWriteError.rejected(status: 409, code: "too_many", message: "Too many stars: unstar some first.") }
        let m = try await open(writer: w)
        m.noticeSeconds = 0.2
        await m.toggleStar()
        #expect(!m.isStarred && m.starredConversations.isEmpty)
        #expect(m.jumpNotice == "Could not change the star: Too many stars: unstar some first.")
        #expect(m.canStar, "a failed request leaves the button usable again")
        try await until { m.jumpNotice == nil }
        #expect(m.jumpNotice == nil)
        // A request that may have run is said as the writes client says it.
        let lost = FixtureReaderWriter { _, _ in throw ReaderWriteError.mayHaveRun("it took too long") }
        m.writer = lost
        await m.toggleStar()
        #expect(m.jumpNotice?.contains("It may have been done") == true && !m.isStarred)
    }

    @Test func oneRequestIsOutAtATime() async throws {
        let w = FixtureReaderWriter()
        let m = try await open(writer: w)
        let first = Task { await m.toggleStar() }
        await m.toggleStar()   // arrives while the first is out
        await first.value
        #expect((await w.calls).count == 1)
        #expect(m.canStar, "the request is over")
    }

    @Test func anIdTheReaderWouldRefuseIsNeverPosted() async throws {
        let id = "has.dot"
        let w = FixtureReaderWriter()
        let m = try await open([.init(id: id, pane: "Odd", exchanges: FX.exchanges(id: id, turns: 3, seed: 2))], session: id, writer: w)
        await m.toggleStar()
        #expect((await w.calls).isEmpty && m.jumpNotice?.hasPrefix("Could not change the star") == true && !m.isStarred)
    }

    // MARK: Jumps

    @Test func aJumpWithNowhereToGoSaysSoForAMoment() async throws {
        let m = try await open([FX.navigationConversation()])
        m.noticeSeconds = 0.2
        m.controller.scrollToBottom(); m.controller.settle()
        // The turns after the newest of yours are short rows now (slice Q6), so that turn can still be below the window's top: the first press goes to it (the end of the
        // text stops the window short), and the second, with the window where the first left it, has nowhere to go.
        m.jump(.nextMine)
        m.jump(.nextMine)
        #expect(m.jumpNotice == "Nothing later from you")
        m.jump(.nextAsk)
        #expect(m.jumpNotice == "No later ask")
        try await until { m.jumpNotice == nil }
        #expect(m.jumpNotice == nil)
        m.controller.scrollToTurn(uid: uid(0)); m.controller.settle()
        m.jump(.previousMine)
        #expect(m.jumpNotice == "Nothing earlier from you", "turn 0 is yours and is where the window is: nothing before it")
    }

    @Test func hiddenMessagesAndFoldedAsksAreNotLandedOn() async throws {
        let m = try await open([FX.navigationConversation()])
        let c = m.controller
        // From the top, the next ask is turn 9, not the folded one at 15; with turn 9's reply hidden it is turn 21.
        c.scrollToTurn(uid: uid(0)); c.settle()
        m.isHidden = { $0 == self.uid(9) && $1 == "reply" }
        m.jump(.nextAsk); c.settle()
        #expect(near(c, uid(21)), "turn 9's reply is hidden, so the jump went on to turn 21")
        m.jump(.nextAsk)
        #expect(m.jumpNotice == "No later ask", "the folded ask at 15 and the ones behind are not landed on")
        // Yours: turn 4 is hidden, so the next one after turn 0 is turn 8.
        c.scrollToTurn(uid: uid(0)); c.settle()
        m.isHidden = { $0 == self.uid(4) && $1 == "message" }
        m.jump(.nextMine); c.settle()
        #expect(near(c, uid(8)))
    }

    @Test func yourNextAndYourPreviousStepThroughTheTurnsYouBegan() async throws {
        let m = try await open([FX.navigationConversation()])
        let c = m.controller
        c.scrollToTurn(uid: uid(0)); c.settle()
        for n in [4, 8, 12] {
            m.jump(.nextMine); c.settle()
            #expect(near(c, uid(n)), "next of yours is turn \(n)")
        }
        for n in [8, 4, 0] {
            m.jump(.previousMine); c.settle()
            #expect(near(c, uid(n)), "previous of yours is turn \(n)")
        }
        #expect(m.jumpNotice == nil)
    }

    @Test func aPreviousThatFindsNothingInTheNewestTurnsWaitsForTheRestAndThenRuns() async throws {
        let dir = try folder([FX.navigationConversation()])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.newestCount = 3
        sized(m)
        // A window shorter than the rows after turn 36, so the window at the end does not show it: only the wait that ran puts it at the top.
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 150)
        #endif
        var asked = false
        m.afterBuild = { [unowned m] in
            guard !asked else { return }
            asked = true
            m.jump(.previousMine)
            #expect(m.jumpNotice == nil, "no note: it is waiting for the rest, which the header already says is loading")
        }
        m.show(session: FX.navigationSession)
        try await until { m.phase == .ready && m.whole }
        // Once the whole conversation was in, the wait ran: a turn of yours is at the top (turn 36 is the newest one of yours).
        try? await Task.sleep(nanoseconds: 300_000_000)
        m.controller.settle()
        // (A wake-up row above it is a short line now, so it can be within the tolerance too: ask for turn 36 itself.)
        let newest = FX.uid(FX.navigationSession, 36)
        #expect(m.turn(newest)?.source == "captain" && near(m.controller, newest), "turn 36 is at \(m.controller.turnTop(uid: newest) ?? .nan)")
    }

    @Test func aConversationSwitchedAwayFromDropsAWaitingJump() async throws {
        let dir = try folder(FX.navigationPickerConversations())
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.newestCount = 3
        sized(m)
        var asked = false
        // While the rest of the first conversation is built, a previous waits; the reader then goes to another conversation.
        m.afterBuild = { [unowned m] in if !asked { asked = true; m.jump(.previousMine); m.show(session: FX.navigationLive) } }
        m.show(session: FX.navigationSession)
        try await until { m.phase == .ready && m.whole && m.session == FX.navigationLive }
        try? await Task.sleep(nanoseconds: 200_000_000)
        m.controller.settle()
        #expect(asked && m.jumpNotice == nil && m.session == FX.navigationLive && m.controller.followsEnd, "the waiting jump did not run in the other conversation")
    }

    @Test func theBareKeysAreTheJumpsAndAnythingElseIsNotTaken() async throws {
        let m = try await open([FX.navigationConversation()])
        let c = m.controller
        c.scrollToTurn(uid: uid(0)); c.settle()
        #expect(c.onKey?("j") == true)
        c.settle()
        #expect(near(c, uid(4)))
        #expect(c.onKey?("k") == true)
        #expect(c.onKey?("n") == true)
        #expect(c.onKey?("x") == false && c.onKey?("J") == false)
    }
}
