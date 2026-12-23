import Testing
import Foundation
@testable import ConnReader

/// Slice Q11 through a real reader on made-up conversations in a temporary folder, with the in-memory stand-in for the reader's permission routes: no
/// server, no Herdr and no real ask.
@Suite("Native reader permissions: the model", .serialized) @MainActor struct PermissionsModelTests {
    static let conv = "permconv"
    static let other = "otherconv"
    static let turns = 8

    func uid(_ n: Int) -> String { FakeReaderData.uid(Self.conv, n) }
    /// The made-up time of the n-th turn.
    func at(_ n: Int) -> Double { 1_796_000_000 + Double(n) * 600 }

    struct Blocked: SendGate {
        func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
    }

    struct Rig {
        let model: ReaderModel
        let stand: FixturePermissions
        let clock: ManualClock
        let writer: FixtureReaderWriter
        let folder: URL
    }

    /// `long` gives the third turn a reply of 300 words, which folds (and is cut again when the column's width changes).
    func conversations(_ n: Int = PermissionsModelTests.turns, long: Bool = false) -> [FakeReaderData.Conversation] {
        var ex = FakeReaderData.exchanges(id: Self.conv, turns: n, seed: 5)
        if long { ex[2]["reply"] = (1...300).map { "word\($0)" }.joined(separator: " "); ex[2]["reply_words"] = nil; ex[2]["verdict"] = "none" }
        return [FakeReaderData.Conversation(id: Self.conv, pane: "Atlas", exchanges: ex),
                FakeReaderData.Conversation(id: Self.other, pane: "Bravo", exchanges: FakeReaderData.exchanges(id: Self.other, turns: 3, seed: 6))]
    }

    /// The made-up asks: one allowed during the fourth turn and one waiting.
    func asks() -> [FixturePermissions.Ask] {
        [FixturePermissions.Ask(id: "pdone", session: Self.conv, tool: "Read", input: #"{"file_path":"/work/catalog/notes.md"}"#, at: at(3) + 10, state: "allowed", answeredAt: at(3) + 20),
         FixturePermissions.Ask(id: "popen", session: Self.conv, at: at(7) + 30, suggestions: ["allow make in this folder"])]
    }

    func rig(_ asks: [FixturePermissions.Ask]? = nil, write: Bool = true, writes: Bool = true, cache: URL? = nil, sharing: FixturePermissions? = nil, long: Bool = false) async throws -> Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("perm-model-\(UUID().uuidString)")
        try FakeReaderData.write(conversations(long: long), to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: cache)
        let writer = FixtureReaderWriter()
        if writes { m.writer = writer }
        let stand = sharing ?? FixturePermissions(asks ?? self.asks(), write: write)
        m.permissions.backend = stand
        let clock = ManualClock()
        m.permissions.clock = clock
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: Self.conv)
        try await waitOnMain({ m.phase == .ready && m.whole }, sourceLocation: #_sourceLocation)
        await m.permissions.refresh()
        return Rig(model: m, stand: stand, clock: clock, writer: writer, folder: dir)
    }

    func text(_ r: Rig, _ n: Int) -> String { r.model.controller.turnText(uid(n)) }

    func link(_ action: String, _ id: String = "popen") -> String { ReaderAction.turn(action, id).link }

    /// Clicks a card's button on the last turn; false when the button is off or not there.
    @discardableResult func click(_ r: Rig, _ action: String, turn: Int = 7) -> Bool {
        guard let at = r.model.controller.offset(ofLink: link(action), inTurn: uid(turn)) else { return false }
        return r.model.controller.activate(link: link(action), atOffset: at)
    }

    @Test func anOpenAskIsOnTheLastTurnAndAnAnsweredOneOnTheTurnItCameIn() async throws {
        let r = try await rig()
        let last = text(r, 7)
        for word in ["NEEDS YOU", "Claude asks to run a command", "make test", "Allow once", "Deny", PermissionRules.coversText, "Claude also offers"] {
            #expect(last.contains(word), "\(word)")
        }
        #expect(text(r, 3).contains("Claude asks to read a file") && text(r, 3).contains("Answered: Allowed once"))
        for n in [0, 1, 2, 4, 5, 6] { #expect(!text(r, n).contains("Claude asks"), "turn \(n)") }
        // The card is on the turn, not part of it: the turns keep their ids and hashes.
        let conv = try LiveConversation.decode(Data(contentsOf: r.folder.appendingPathComponent("s/\(Self.conv).json")))
        #expect(r.model.controller.uids == conv.turns.map(\.uid) && r.model.controller.hashes == conv.turns.map(\.hash))
    }

    @Test func aNewColumnWidthCutsTheFoldedTextsAgainAndTheCardsStayOnTheirTurns() async throws {
        let r = try await rig(long: true)
        let c = r.model.controller
        let folded = text(r, 2)
        #expect(folded.contains("Show full reply (300 words)") && text(r, 7).contains("Allow once") && text(r, 3).contains("Answered: Allowed once"))
        // A narrower column: the model cuts every folded text again (parity slice Q8) and puts the result in the view; the cards are not in what it builds.
        c.container.frame = CGRect(x: 0, y: 0, width: 400, height: 700)
        try await waitOnMain({ c.settle(); return text(r, 2) != folded }, sourceLocation: #_sourceLocation)
        #expect(text(r, 7).contains("Allow once") && text(r, 7).contains("Deny"), "the open ask's buttons are still on the last turn")
        #expect(text(r, 3).contains("Answered: Allowed once"), "an answered card is still on its turn")
        // And the cards are the ones the model counts as drawn: a later change to an ask redraws them.
        #expect(click(r, "perm-allow") && text(r, 7).contains("Undo 3"))
    }

    @Test func undoInsideTheWindowSendsNothing() async throws {
        let r = try await rig()
        #expect(click(r, "perm-allow"))
        #expect(text(r, 7).contains("Undo 3") && text(r, 7).contains("Allowing in 3 s \u{00B7} nothing has been answered yet"))
        r.clock.advance(1.1)
        #expect(text(r, 7).contains("Undo 2"))
        #expect(click(r, "perm-undo"))
        #expect(text(r, 7).contains(PermissionRules.coversText))
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
    }

    @Test func denyIsSentOnceAfterThreeSecondsWithTheDigestTheCardShowed() async throws {
        let r = try await rig()
        #expect(click(r, "perm-deny"))
        let again = click(r, "perm-allow"), other = click(r, "perm-deny")
        #expect(!again && !other, "the buttons are off while an answer is held")
        r.clock.advance(2.9)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
        r.clock.advance(0.2)
        try await waitOnMain({ text(r, 7).contains("Answered: Denied") }, sourceLocation: #_sourceLocation)
        #expect(await r.stand.answers == [FixturePermissions.Answer(id: "popen", shown: "digest-popen", decision: "deny", machine: nil)])
        #expect(!text(r, 7).contains("Allow once"))
    }

    @Test func escapeInTheReaderTakesAHeldAnswerBack() async throws {
        let r = try await rig()
        #expect(r.model.controller.onKey?("\u{1b}") != true, "nothing is held")
        click(r, "perm-allow")
        #expect(r.model.controller.onKey?("\u{1b}") == true)
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
        #expect(text(r, 7).contains("Allow once"))
    }

    @Test func escapeOnTheDocumentsViewTakesAHeldAnswerBack() async throws {
        let r = try await rig()
        r.model.openDocuments()
        #expect(!r.model.takeBackOnDocumentsEscape(), "nothing is held")
        r.model.closeDocuments()
        #expect(click(r, "perm-allow"))
        #expect(!r.model.takeBackOnDocumentsEscape(), "the view is closed")
        r.model.openDocuments()
        #expect(r.model.takeBackOnDocumentsEscape())
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
        #expect(text(r, 7).contains("Allow once"))
    }

    @Test func aRefusedAnswerSaysWhyAndCanBeAnsweredAgain() async throws {
        let r = try await rig()
        let why = "The agent is not at a permission prompt now (it moved on), so nothing was answered."
        await r.stand.refuse(with: .rejected(status: 409, code: "moved_on", message: why))
        click(r, "perm-allow")
        r.clock.advance(3.1)
        try await waitOnMain({ text(r, 7).contains("Not answered: \(why)") }, sourceLocation: #_sourceLocation)
        #expect(r.model.controller.offset(ofLink: link("perm-allow"), inTurn: uid(7)) != nil)
        #expect(await r.stand.answers.count == 1)
        // And a second press is held as the first was: nothing of the first one is still in the way.
        #expect(click(r, "perm-allow"))
        #expect(text(r, 7).contains("Undo 3"))
    }

    @Test func aReaderThatCannotWriteAndTheWritesSettingOffShowNoButtons() async throws {
        let readOnly = try await rig(write: false)
        #expect(text(readOnly, 7).contains(PermissionRules.readOnlyText) && !text(readOnly, 7).contains("Allow once"))
        let off = try await rig(writes: false)
        #expect(text(off, 7).contains(PermissionRules.writesOffText) && !text(off, 7).contains("Allow once"))
        off.model.permissions.answer("popen", "allow")
        off.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await off.stand.answers.isEmpty)
    }

    @Test func writesTurnedOffInTheWindowTakesTheAnswerAndTheButtonsBack() async throws {
        let r = try await rig()
        r.model.writesMaker = { nil }
        #expect(click(r, "perm-allow"))
        #expect(r.model.setWrites(false))
        #expect(text(r, 7).contains(WritesWords.controlOff) && !text(r, 7).contains("Undo") && !text(r, 7).contains("Allow once"))
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
    }

    @Test func writesTurnedOffInTheReaderColumnTakeAWatchColumnsAnswerBackForGood() async throws {
        let column = try await rig(writes: false)
        let reader = ReaderModel(source: column.model.source, cacheDir: nil)
        reader.writesMaker = { WritesKit(writer: FixtureReaderWriter(), sender: FixtureSender()) }
        let readerBar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: nil)
        reader.bar = readerBar
        #expect(reader.setWrites(true, saving: false))
        column.model.permissions.writerSource = { [weak reader] in reader?.writer }
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: nil)
        bar.followSender(of: readerBar)
        column.model.bar = bar
        await column.model.permissions.refresh()
        #expect(click(column, "perm-allow"))
        #expect(reader.setWrites(false))
        #expect(text(column, 7).contains(WritesWords.controlOff) && !text(column, 7).contains("Undo") && !text(column, 7).contains("Allow once"))
        #expect(reader.setWrites(true))
        column.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await column.stand.answers.isEmpty)
        #expect(text(column, 7).contains("Allow once"))
    }

    /// A Watch column holds the Reader column's writer only by asking for it: one that is gone when the window ends sends nothing.
    @Test func aWriterThatGoesInTheWindowSendsNothing() async throws {
        let r = try await rig()
        #expect(click(r, "perm-allow"))
        r.model.writer = nil
        r.clock.advance(3.1)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
    }

    @Test func theMessageBarPointsAtTheCardAndItsEscapeTakesTheAnswerBack() async throws {
        let r = try await rig()
        let bar = MessageBarModel(sender: FixtureSender(), gate: Blocked())
        r.model.bar = bar
        #expect(bar.disabledReason == SendNames.askBlockedReason("Atlas", open: true))
        click(r, "perm-allow")
        #expect(bar.handle(.escape))
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
        // With the ask answered elsewhere the page's other words come back.
        await r.stand.end("popen", state: "elsewhere")
        await r.model.permissions.refresh()
        #expect(bar.disabledReason == SendNames.askBlockedReason("Atlas", open: false))
        #expect(!bar.handle(.escape))
        #expect(text(r, 7).contains("Answered in the pane, not here"))
    }

    @Test func anEscapeThatDropsThePointerTakesTheAnswerBackToo() async throws {
        let r = try await rig()
        let bar = MessageBarModel(sender: FixtureSender(), gate: Blocked())
        r.model.bar = bar
        bar.point(DraftTarget(title: "Reply to Atlas", pointer: "Re your reply: "))
        #expect(bar.target != nil)
        #expect(click(r, "perm-allow"))
        #expect(bar.handle(.escape))
        #expect(bar.target == nil)
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
    }

    /// Through the route that feeds it: the index the reader reads names the machines and says which answer.
    @Test func aMachineThatStopsAnsweringTakesTheButtonsOfItsAsk() async throws {
        let r = try await rig([FixturePermissions.Ask(id: "popen", session: Self.conv, at: at(7) + 30, machine: "studio")])
        #expect(text(r, 7).contains("Allow once"))
        let file = r.folder.appendingPathComponent("index.json")
        var index = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for (status, buttons) in [("down", false), ("up", true)] {
            index["machines"] = [["id": "studio", "label": "Studio", "status": status]]
            try JSONSerialization.data(withJSONObject: index).write(to: file, options: .atomic)
            await r.model.pollOnce()
            #expect(text(r, 7).contains("Allow once") == buttons, "\(status)")
            #expect(text(r, 7).contains("Studio is not reachable") != buttons, "\(status)")
        }
    }

    /// As on the page, the window still ends and the answer goes out; the server refuses an ask that is over and the record stays.
    @Test func anAskAnsweredInThePaneDuringTheWindowShowsItsRecord() async throws {
        let r = try await rig()
        #expect(click(r, "perm-allow"))
        await r.stand.end("popen", state: "elsewhere")
        await r.model.permissions.refresh()
        #expect(text(r, 7).contains("Answered in the pane, not here"))
        #expect(!text(r, 7).contains("Undo 3"))
        r.clock.advance(3.1)
        for _ in 0..<200 {
            if !(await r.stand.answers.isEmpty) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.count == 1)
        #expect(text(r, 7).contains("Answered in the pane, not here"))
    }

    @Test func aNewTurnTakesTheOpenCardWithIt() async throws {
        let r = try await rig()
        try FakeReaderData.write(conversations(Self.turns + 1), to: r.folder)
        let conv = try LiveConversation.decode(Data(contentsOf: r.folder.appendingPathComponent("s/\(Self.conv).json")))
        await r.model.apply(conv)
        #expect(!text(r, 7).contains("Claude asks to run a command") && text(r, 8).contains("Claude asks to run a command"))
    }

    @Test func aLiveUpdateLeavesSomeoneReadingALongCardWhereTheyAre() async throws {
        let command = (0..<200).map { "echo step-\($0)" }.joined(separator: #"\n"#)
        let r = try await rig([FixturePermissions.Ask(id: "popen", session: Self.conv, input: #"{"command":"\#(command)"}"#, at: at(7) + 30)])
        let c = r.model.controller
        c.scrollToBottom()
        c.setScrollY(c.scrollY - 1000)
        #expect(!c.followsEnd)
        let top = try #require(c.turnTop(uid: uid(7)))
        var exchanges = conversations()[0].exchanges
        exchanges[7]["input"] = "The last turn gained a little."
        await r.model.apply(try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": Self.conv, "exchanges": exchanges])))
        #expect(!c.followsEnd)
        let after = try #require(c.turnTop(uid: uid(7)))
        #expect(abs(after - top) < 2)
        #expect(text(r, 7).contains("The last turn gained a little.") && text(r, 7).contains("echo step-199"))
    }

    @Test func aTurnBuiltAgainKeepsItsCardAndAnotherConversationHasNone() async throws {
        let r = try await rig()
        r.model.marksChanged([uid(7), uid(3)])
        #expect(text(r, 7).contains("Claude asks to run a command") && text(r, 3).contains("Claude asks to read a file"))
        r.model.show(session: Self.other)
        try await waitOnMain({ r.model.phase == .ready && r.model.whole }, sourceLocation: #_sourceLocation)
        #expect(r.model.controller.uids.allSatisfy { !r.model.controller.turnText($0).contains("Claude asks") })
        r.model.show(session: Self.conv)
        try await waitOnMain({ r.model.phase == .ready && r.model.whole && text(r, 7).contains("Claude asks to run a command") }, sourceLocation: #_sourceLocation)
    }

    @Test func permissionAsksTurnedOffTakeTheCardsAway() async throws {
        let r = try await rig()
        await r.stand.setOff(true)
        await r.model.permissions.refresh()
        #expect(!text(r, 7).contains("Claude asks") && !text(r, 3).contains("Claude asks"))
    }

    /// A Watch column's two ways out: it closes (`release`), or another conversation takes it (`takeBackHeldAnswer`, then `show`).
    @Test func aReaderThatIsClosedOrMovedSendsNoHeldAnswer() async throws {
        let closed = try await rig()
        #expect(click(closed, "perm-allow"))
        closed.model.release()
        let moved = try await rig()
        #expect(click(moved, "perm-allow"))
        moved.model.takeBackHeldAnswer()
        moved.model.show(session: Self.other)
        closed.clock.advance(10)
        moved.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await closed.stand.answers.isEmpty)
        #expect(await moved.stand.answers.isEmpty)
        // Both alive to here, so nothing passes only because a reader was freed with its timer.
        withExtendedLifetime((closed.model, moved.model)) {}
    }

    /// The Reader column and a Watch column each keep their own list: what one answers the other shows at its next look.
    @Test func aSecondReaderShowsWhatTheFirstAnswered() async throws {
        let first = try await rig()
        let second = try await rig(sharing: first.stand)
        #expect(text(second, 7).contains("Allow once"))
        #expect(click(first, "perm-deny"))
        first.clock.advance(3.1)
        try await waitOnMain({ text(first, 7).contains("Answered: Denied") }, sourceLocation: #_sourceLocation)
        await second.model.permissions.refresh()
        #expect(text(second, 7).contains("Answered: Denied"))
        #expect(!text(second, 7).contains("Allow once"))
        #expect(await first.stand.answers.count == 1)
    }

    @Test func aReloadTakesTheHeldAnswerBack() async throws {
        let r = try await rig()
        #expect(click(r, "perm-allow"))
        r.model.reload()
        r.clock.advance(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await r.stand.answers.isEmpty)
        try await waitOnMain({ r.model.phase == .ready && r.model.whole && text(r, 7).contains("Allow once") }, sourceLocation: #_sourceLocation)
        #expect(text(r, 3).contains("Answered: Allowed once"), "the record is still under its turn")
    }

    @Test func theBuildCacheHoldsNoCard() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("perm-cache-\(UUID().uuidString)")
        let r = try await rig(cache: cache)
        #expect(text(r, 7).contains("Claude asks"))
        try await waitOnMain({ r.model.cacheWrites > 0 }, sourceLocation: #_sourceLocation)
        let kept = BuildCache.load(cache, id: try #require(r.model.entry?.cacheKey))
        #expect(!kept.isEmpty && kept.values.allSatisfy { !$0.text.contains("Claude asks") })
    }
}
