import Testing
import Foundation
import SwiftUI
@testable import ConnReader

/// A backend that wraps the stand-in and lets a test change what a read or a write does.
final class MarksProbe: MarksBackend, @unchecked Sendable {
    let inner: FixtureMarks
    private let lock = NSLock()
    private var _reads = 0
    var writeError: Error?
    /// How long a read waits after it has taken its answer: the answer is old by the time it is returned.
    var readDelay: Double = 0
    var failReads = false
    init(_ inner: FixtureMarks) { self.inner = inner }
    var reads: Int { lock.lock(); defer { lock.unlock() }; return _reads }
    func read(_ kind: MarkKind) async throws -> Data {
        lock.lock(); _reads += 1; lock.unlock()
        if failReads { throw ReaderWriteError.notSent("the reader could not be reached") }
        let d = try await inner.read(kind)
        if readDelay > 0 { try await Task.sleep(nanoseconds: UInt64(readDelay * 1e9)) }
        return d
    }
    func write(_ kind: MarkKind, _ body: [String: Any]) async throws -> Data {
        if let e = writeError { throw e }
        return try await inner.write(kind, body)
    }
}

/// Slice C3's model on made-up conversations in a temporary folder and the in-memory stand-in for the reader's stores.
@Suite("Native reader marks: the model", .serialized) @MainActor struct MarksModelTests {
    static let conv = "markconv"
    func uid(_ n: Int) -> String { FakeReaderData.uid(Self.conv, n) }

    func folder(_ convs: [FakeReaderData.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("marks-model-\(UUID().uuidString)")
        try FakeReaderData.write(convs, to: dir)
        return dir
    }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    /// A reader on the made-up conversation with `turns` turns, the stand-in as the marks' backend, the conversation open and the marks read.
    func rig(turns: Int = 12, seeded: FixtureMarks = FixtureMarks(), more: [FakeReaderData.Conversation] = [], longMessageAt: Int? = nil) async throws -> (model: ReaderModel, marks: MarksModel, probe: MarksProbe, fixture: FixtureMarks) {
        var exchanges = FakeReaderData.exchanges(id: Self.conv, turns: turns, seed: 5)
        if let n = longMessageAt { exchanges[n]["input"] = Array(repeating: "A line of a long message.", count: 120).joined(separator: "\n") }
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Marks", exchanges: exchanges)
        let dir = try folder([conv] + more)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        let probe = MarksProbe(seeded)
        m.marks.backend = probe
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: Self.conv)
        try await until { m.phase == .ready && m.whole && m.marks.loaded }
        return (m, m.marks, probe, seeded)
    }

    /// A turn's text, with a button's no-break spaces read as spaces ("Show again").
    func text(_ m: ReaderModel, _ n: Int) -> String { m.controller.turnText(uid(n)).spaced }

    /// Where a turn's "Reply" line is, from the top of the window.
    func replyTop(_ m: ReaderModel, _ n: Int) -> CGFloat {
        let c = m.controller
        guard let line = c.offset(ofLink: ReaderAction.turn("queue", "reply").link, inTurn: uid(n)) else { return 9999 }
        return c.y(ofOffset: line) - c.scrollY
    }

    // MARK: The next queued reply (the page's `q`, slice Q5)

    @Test func theNextQueuedReplyIsTheFirstOfTheQueueAndAnEmptyQueueSaysSo() async throws {
        let r = try await rig()
        r.marks.openNextQueued()
        #expect(r.marks.notice?.text == "The queue is empty")
        await r.marks.toggle(.queue, uid: uid(7), part: .reply)
        await r.marks.toggle(.queue, uid: uid(2), part: .reply)
        r.model.controller.scrollToBottom()
        r.marks.openNextQueued()
        #expect(abs(replyTop(r.model, 2) - 8) < 120, "the queued reply with the oldest reply time is at the top, whatever was queued first")
        #expect(r.marks.queueHere.count == 2, "it stays queued")
    }

    @Test func aQueuedReplyUnderALongMessageComesToTheTopItself() async throws {
        let r = try await rig(longMessageAt: 2)
        r.model.toggle("message", atTurn: 2)
        await r.marks.toggle(.queue, uid: uid(2), part: .reply)
        r.model.controller.scrollToBottom()
        r.marks.openNextQueued()
        #expect(abs(replyTop(r.model, 2) - 8) < 120, "q lands on the reply's line")
        #expect((r.model.controller.turnTop(uid: uid(2)) ?? 0) < -700, "the message is above the window")
        r.model.controller.scrollToBottom()
        r.marks.open(try #require(r.marks.queueHere.first))
        #expect(abs(replyTop(r.model, 2) - 8) < 120, "so does the Queue panel's row")
    }

    @Test func theNextQueuedReplyWaitsForTheWholeConversation() async throws {
        let r = try await rig()
        await r.marks.toggle(.queue, uid: uid(2), part: .reply)
        await r.marks.toggle(.queue, uid: uid(11), part: .reply)
        r.model.newestCount = 3
        var asked = false
        r.model.afterBuild = { [unowned m = r.model] in
            guard !asked else { return }
            asked = true
            m.marks.openNextQueued()
            #expect(m.marks.notice == nil)
        }
        r.model.reload()
        r.marks.openNextQueued()
        #expect(r.marks.notice == nil, "a conversation that is loading has no queue to speak of")
        try await until { r.model.phase == .ready && r.model.whole }
        try? await Task.sleep(nanoseconds: 300_000_000)
        r.model.controller.settle()
        #expect(asked && abs(replyTop(r.model, 2) - 8) < 120, "the oldest, which was not among the newest turns")
    }

    // MARK: Pin, hide and queue from a turn's button

    @Test func aPinRoundTripChangesTheButtonTheKeysAndTheStore() async throws {
        let r = try await rig()
        #expect(r.marks.loaded && r.marks.store.pins.isEmpty && r.model.openKeys(of: uid(3)).isEmpty)
        #expect(text(r.model, 3).contains("Pin") && !text(r.model, 3).contains("Pinned"))
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        #expect(r.marks.store.pins.map(\.key) == [uid(3) + ":reply"] && r.marks.store.pins[0].conv == Self.conv)
        #expect(r.marks.store.pins.first?.at == (r.model.turn(uid(3))?.replyAt ?? -1), "a reply is pinned at its own time")
        #expect(await r.fixture.writes[.pin] == 1)
        #expect(r.model.openKeys(of: uid(3)) == ["pinned:reply"])
        #expect(text(r.model, 3).contains("Pinned"), "the button follows the state")
        // A message's pin is a different key, and neighbours are untouched.
        await r.marks.toggle(.pin, uid: uid(3), part: .message)
        #expect(r.marks.store.pins.count == 2 && r.model.openKeys(of: uid(3)) == ["pinned:in", "pinned:reply"] && r.model.openKeys(of: uid(4)).isEmpty)
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        await r.marks.toggle(.pin, uid: uid(3), part: .message)
        #expect(r.marks.store.pins.isEmpty && r.model.openKeys(of: uid(3)).isEmpty && !text(r.model, 3).contains("Pinned"))
    }

    @Test func aTurnBuiltWithAMarkIsTheSameTextAsOneBuiltWithItAtTheStart() async throws {
        let r = try await rig()
        await r.marks.toggle(.pin, uid: uid(5), part: .reply)
        let rebuilt = text(r.model, 5)
        let turn = try #require(r.model.turn(uid(5)))
        let fresh = TurnTextMaker.make(turn, open: ["pinned:reply"]).text.spaced
        #expect(rebuilt == fresh)
        // A conversation opened with the mark already there builds the turn with it.
        let seeded = FixtureMarks(pins: [Mark(key: uid(5) + ":reply", conv: Self.conv, at: 1, stamp: 2)])
        let r2 = try await rig(seeded: seeded)
        #expect(text(r2.model, 5) == fresh && r2.model.openKeys(of: uid(5)) == ["pinned:reply"])
    }

    @Test func hidingAMessageLeavesItOutAndShowingTheHiddenDrawsItMuted() async throws {
        let r = try await rig()
        let words = try #require(r.model.turn(uid(4))).message
        #expect(text(r.model, 4).contains(words))
        await r.marks.toggle(.hide, uid: uid(4), part: .message)
        #expect(r.marks.store.hidden.map(\.key) == [uid(4) + ":in"])
        #expect(!text(r.model, 4).contains(words) && text(r.model, 4).contains("Reply"), "the message is not drawn and its reply is")
        #expect(r.model.isHidden(uid(4), "message") && !r.model.isHidden(uid(4), "reply") && !r.model.isHidden(uid(5), "message"))
        #expect(r.marks.notice?.text == "Hid the message." && r.marks.notice?.undoLabel == "Undo")
        r.marks.setShowHidden(true)
        #expect(text(r.model, 4).contains(words) && text(r.model, 4).contains("Show again"))
        #expect(!r.model.isHidden(uid(4), "message"), "the jumps no longer skip a hidden turn that is on show")
        r.marks.setShowHidden(false)
        #expect(!text(r.model, 4).contains(words))
        // Undo (the notice's own button) shows it again.
        r.marks.undoNotice()
        try await until { r.marks.store.hidden.isEmpty }
        #expect(r.marks.store.hidden.isEmpty && text(r.model, 4).contains(words))
    }

    @Test func theHeadersHiddenShowsTheHiddenPartsInPlaceAndASecondPressLeavesThemOut() async throws {
        let r = try await rig(seeded: FixtureMarks(hidden: [Mark(key: uid(5) + ":reply", conv: Self.conv, at: 1, stamp: 2)]))
        func pill() -> HeaderPill? { HeaderRules.pills(r.model.headerPillState).first { $0.kind == .hidden } }
        #expect(pill()?.label == "Hidden \u{00B7} 1" && pill()?.pressed == false && !text(r.model, 5).contains("Step 5"))
        r.model.press(.hidden)
        #expect(r.marks.showHidden && r.marks.panel == nil && pill()?.pressed == true)
        #expect(text(r.model, 5).contains("Step 5") && text(r.model, 5).contains("Show again"))
        r.model.press(.hidden)
        #expect(!r.marks.showHidden && pill()?.pressed == false && !text(r.model, 5).contains("Step 5"))
        r.model.press(.hidden)
        await r.marks.toggle(.hide, uid: uid(5), part: .reply)  // what the part's own "Show again" does
        #expect(r.marks.store.hidden.isEmpty && pill()?.label == "Hidden" && pill()?.pressed == true, "the pill stays while on show, to be pressed off")
        r.model.press(.hidden)
        #expect(pill() == nil && text(r.model, 5).contains("Step 5"))
    }

    @Test func aTurnWithBothPartsHiddenIsOneThinLineAndKeepsItsPlace() async throws {
        let r = try await rig()
        let before = r.model.controller.turnCount
        await r.marks.toggle(.hide, uid: uid(6), part: .message)
        await r.marks.toggle(.hide, uid: uid(6), part: .reply)
        #expect(r.model.controller.turnCount == before && r.model.turnCount == before && r.model.controller.uids.dropFirst(6).first == uid(6))
        #expect(text(r.model, 6) == "\n")
        // It can still be gone to, and the turns around it are as they were.
        r.model.go(to: uid(6))
        #expect(!r.model.pinMissed && text(r.model, 5).contains("Step 5") && text(r.model, 7).contains("Step 7"))
        r.marks.setShowHidden(true)
        #expect(text(r.model, 6).contains("Step 6") && text(r.model, 6).components(separatedBy: "Show again").count == 3, "each part has its own Show again")
    }

    @Test func aReplyIsQueuedAndDoneAndUndoneWithTheStoresOwnStamp() async throws {
        let r = try await rig()
        await r.marks.toggle(.queue, uid: uid(2), part: .reply)
        await r.marks.toggle(.queue, uid: uid(7), part: .reply)
        #expect(r.marks.queueHere.map(\.key) == [uid(2) + ":reply", uid(7) + ":reply"] && text(r.model, 2).contains("Done") && text(r.model, 7).contains("Done"))
        #expect(r.model.openKeys(of: uid(2)).contains("queued:reply") && r.model.openKeys(of: uid(2)).contains { $0.hasPrefix("queuepos:") })
        let stamp = try #require(r.marks.queueHere.first).queued
        await r.marks.toggle(.queue, uid: uid(2), part: .reply)
        #expect(r.marks.queueHere.map(\.key) == [uid(7) + ":reply"] && text(r.model, 2).contains("Queue") && r.marks.notice?.text == "Done \u{00B7} 1 left")
        r.marks.undoNotice()
        try await until { r.marks.queueHere.count == 2 }
        #expect(r.marks.queueHere.map(\.key) == [uid(2) + ":reply", uid(7) + ":reply"] && r.marks.queueHere.first?.queued == stamp, "Undo puts the reply back with the stamp it had")
        // Clear and bring everything back.
        await r.marks.clearQueue()
        #expect(r.marks.queueHere.isEmpty && r.marks.notice?.text == "Cleared 2" && !text(r.model, 7).contains("Done"))
        r.marks.undoNotice()
        try await until { r.marks.queueHere.count == 2 }
        #expect(r.marks.queueHere.count == 2)
        // A message cannot be queued.
        await r.marks.toggle(.queue, uid: uid(2), part: .message)
        #expect(r.marks.queueHere.count == 2)
    }

    @Test func undoPutsTheRepliesBackInTheConversationTheyCameFromEvenAfterASwitch() async throws {
        let other = FakeReaderData.Conversation(id: "elsewhere", pane: "Elsewhere", exchanges: FakeReaderData.exchanges(id: "elsewhere", turns: 4, seed: 9))
        let r = try await rig(more: [other])
        await r.marks.toggle(.queue, uid: uid(2), part: .reply)
        await r.marks.toggle(.queue, uid: uid(3), part: .reply)
        await r.marks.clearQueue()
        #expect(r.marks.queueHere.isEmpty && r.marks.notice?.undoLabel == "Undo")
        r.model.show(session: "elsewhere")
        try await until { r.model.entry?.id == "elsewhere" && r.model.phase == .ready && r.model.whole }
        r.marks.undoNotice()
        try await until { r.marks.store.queue(in: [Self.conv]).count == 2 }
        #expect(r.marks.store.queue(in: [Self.conv]).count == 2 && r.marks.queueHere.isEmpty, "back in the conversation they came from, not the one on screen")
    }

    @Test func aLongQueueIsPutBackInSeveralSmallRestores() async throws {
        let items = (0..<120).map { QueueItem(key: String(format: "uid%05d:reply", $0), at: Double($0), queued: Date().timeIntervalSince1970 * 1000) }
        let r = try await rig(seeded: FixtureMarks(queues: [QueueEntry(conv: Self.conv, items: items, at: 1)]))
        #expect(r.marks.queueHere.count == 120)
        await r.marks.clearQueue()
        #expect(r.marks.queueHere.isEmpty)
        r.marks.undoNotice()
        try await until { r.marks.queueHere.count == 120 }
        let queueWrites = await r.fixture.writes[.queue]
        #expect(r.marks.queueHere.count == 120 && queueWrites == 4, "one clear and three restores of at most 50")
    }

    @Test func aPinsLabelIsSavedAsOneLineOfEightyCharacters() async throws {
        let r = try await rig()
        await r.marks.toggle(.pin, uid: uid(1), part: .reply)
        let pin = try #require(r.marks.store.pins.first)
        let ok = await r.marks.describe(pin, "  A  label\nover two lines " + String(repeating: "x", count: 120))
        #expect(ok)
        let d = r.marks.store.pins.first?.description ?? ""
        #expect(d.count <= 80 && d.hasPrefix("A label over two lines xxx") && !d.contains("\n"))
        #expect(await r.marks.describe(pin, ""))
        #expect(r.marks.store.pins.count == 1 && r.marks.store.pins.first?.description == nil)
    }

    // MARK: Staying true when things go wrong

    @Test func aRefusedWriteIsNotShownAsSavedAndTheLabelDoesNotMove() async throws {
        let r = try await rig()
        r.probe.writeError = ReaderWriteError.refused(403)
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        #expect(r.marks.store.pins.isEmpty && r.model.openKeys(of: uid(3)).isEmpty && !text(r.model, 3).contains("Pinned"))
        #expect(r.marks.notice?.isError == true && r.marks.notice?.text.contains("refused") == true && r.marks.notice?.text.hasPrefix("Could not change the pin") == true)
        // A write the reader answered with a reason says that reason.
        r.probe.writeError = ReaderWriteError.rejected(status: 409, code: "too_many", message: "Too many pins: unpin some first.")
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        #expect(r.marks.notice?.text == "Could not change the pin: Too many pins: unpin some first.")
    }

    @Test func aWriteThatMayHaveRunSaysSoAndReadsAgain() async throws {
        let seeded = FixtureMarks()
        let r = try await rig(seeded: seeded)
        r.probe.writeError = ReaderWriteError.mayHaveRun("it took too long")
        let before = r.probe.reads
        // The reader did save it (the answer was lost): the fresh read shows the truth.
        _ = try await seeded.write(.pin, MarksStore.pinBody(key: uid(3) + ":reply", conv: Self.conv, at: 5))
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        #expect(r.marks.notice?.text.contains("may not have been saved: reading it again") == true)
        #expect(r.probe.reads > before)
        #expect(r.marks.store.pins.map(\.key) == [uid(3) + ":reply"] && text(r.model, 3).contains("Pinned"))
    }

    @Test func aReadThatStartedBeforeAWriteFinishedIsDropped() async throws {
        let r = try await rig()
        r.probe.readDelay = 0.4
        let slow = Task { await r.marks.refresh() }
        try await Task.sleep(nanoseconds: 100_000_000)
        r.probe.readDelay = 0
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        #expect(r.marks.store.pins.count == 1)
        await slow.value
        #expect(r.marks.store.pins.count == 1 && r.model.openKeys(of: uid(3)) == ["pinned:reply"], "the old answer did not put the pin away")
    }

    @Test func aChangeMadeElsewhereIsTakenInByTheNextRead() async throws {
        let seeded = FixtureMarks()
        let r = try await rig(seeded: seeded)
        _ = try await seeded.write(.pin, MarksStore.pinBody(key: uid(8) + ":in", conv: Self.conv, at: 5))
        #expect(r.model.openKeys(of: uid(8)).isEmpty)
        await r.marks.refresh()
        #expect(r.model.openKeys(of: uid(8)) == ["pinned:in"] && text(r.model, 8).contains("Pinned"))
        _ = try await seeded.write(.pin, MarksStore.unpinBody(key: uid(8) + ":in"))
        await r.marks.refresh()
        #expect(r.model.openKeys(of: uid(8)).isEmpty)
    }

    @Test func aReadThatFailsKeepsTheListsAndSaysWhy() async throws {
        let r = try await rig(seeded: FixtureMarks(pins: [Mark(key: uid(3) + ":in", conv: Self.conv, at: 1, stamp: 2)]))
        await r.marks.refresh()
        #expect(r.marks.store.pins.count == 1 && r.marks.readProblem == nil)
        r.probe.failReads = true
        await r.marks.refresh()
        #expect(r.marks.store.pins.count == 1 && r.marks.readProblem != nil && r.model.openKeys(of: uid(3)) == ["pinned:in"])
    }

    @Test func withWritesOffEveryControlSaysSoAndNothingIsSent() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Marks", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 6, seed: 5))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        m.show(session: Self.conv)
        try await until { m.phase == .ready && m.whole }
        #expect(m.writer == nil && m.marks.backend == nil && !m.marks.canWrite)
        for kind in MarkKind.allCases { await m.marks.toggle(kind, uid: uid(2), part: .reply) }
        #expect(m.marks.notice?.text == MarksModel.writesOffText && m.marks.notice?.isError == true)
        let pin = Mark(key: uid(2) + ":reply", conv: Self.conv, at: 1)
        await m.marks.unpin(pin); await m.marks.done("x:reply"); await m.marks.clearQueue()
        #expect(await m.marks.describe(pin, "x") == false && m.marks.store == MarksStore())
        #expect(MarksModel.writesOffText.hasPrefix("Writes are off"))
        // Clicking the button in the text does the same.
        let link = "conn-reader:turn?a=pin&v=reply"
        let at = m.controller.offset(ofLink: link, inTurn: uid(2))
        #expect(at != nil && m.controller.activate(link: link, atOffset: at ?? 0))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(m.marks.store.pins.isEmpty)
    }

    @Test func aWriterTheModelHoldsIsEnoughToWrite() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Marks", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 4, seed: 5))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        #expect(!m.marks.canWrite)
        m.writer = FixtureReaderWriter()
        #expect(m.marks.canWrite)
    }

    @Test func listsThatCouldNotBeReadAreNotShownAsEmpty() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Marks", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 4, seed: 5))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        let probe = MarksProbe(FixtureMarks(pins: [Mark(key: uid(1) + ":in", conv: Self.conv, at: 1, stamp: 2)]))
        probe.failReads = true
        m.marks.backend = probe
        #expect(m.marks.unreadText == "Reading the marks\u{2026}", "nothing is read yet")
        m.show(session: Self.conv)
        try await until { m.phase == .ready && m.whole && m.marks.readProblem != nil }
        #expect(!m.marks.loaded && m.marks.store.pins.isEmpty && m.marks.unreadText?.hasPrefix("The marks could not be read: ") == true)
        probe.failReads = false
        await m.marks.refresh()
        #expect(m.marks.loaded && m.marks.pinsHere.count == 1 && m.marks.unreadText == nil)
        probe.failReads = true
        await m.marks.refresh()
        #expect(m.marks.pinsHere.count == 1 && m.marks.unreadText?.hasSuffix("a list may be missing or out of date.") == true)
    }

    // MARK: A reader without the marks (a Watch column)

    /// A released reader asks for the marks no more. No view is left to say it went off screen (ROADMAP N213), so `release()` says it.
    @Test func aReleasedReaderStopsReadingTheMarks() async throws {
        let r = try await rig()
        r.marks.pollInterval = 0.05
        r.model.setVisible(true)
        let before = r.probe.reads
        try await until { r.probe.reads >= before + 6 }
        r.model.release()
        try await Task.sleep(nanoseconds: 200_000_000)  // a read already on its way ends
        let after = r.probe.reads
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(r.probe.reads == after)
    }

    static let markLinks = ["conn-reader:turn?a=pin&v=in", "conn-reader:turn?a=hide&v=in", "conn-reader:turn?a=pin&v=reply", "conn-reader:turn?a=hide&v=reply", "conn-reader:turn?a=queue&v=reply"]

    @Test func aReaderWithoutTheMarksDrawsNoMarkButtonAndReadsNothing() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Marks", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 6, seed: 5))
        let source = FolderReaderSource(folder: try folder([conv]))
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("marks-off-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let m = ReaderModel(source: source, cacheDir: cache, withMarks: false)
        let probe = MarksProbe(FixtureMarks(pins: [Mark(key: uid(2) + ":reply", conv: Self.conv, at: 1, stamp: 2)]))
        m.marks.backend = probe
        m.marks.pollInterval = 0.05
        m.show(session: Self.conv)
        m.setVisible(true)
        try await until { m.phase == .ready && m.whole && m.cacheWrites > 0 }
        try await Task.sleep(nanoseconds: 200_000_000)
        m.setVisible(false)
        #expect(probe.reads == 0 && !m.marks.loaded && m.marks.store == MarksStore(), "no read of the marks")
        for link in Self.markLinks { #expect(m.controller.offset(ofLink: link, inTurn: uid(2)) == nil, "\(link)") }
        // A reader with the marks on the same cache folder draws its buttons: it never takes the turns built without them.
        let full = ReaderModel(source: source, cacheDir: cache)
        full.marks.backend = FixtureMarks()
        full.show(session: Self.conv)
        try await until { full.phase == .ready && full.whole }
        for link in Self.markLinks { #expect(full.controller.offset(ofLink: link, inTurn: uid(2)) != nil, "\(link)") }
    }

    /// Opens the conversation in a reader on this cache folder, waits for what it built to be saved, and returns what it took from the cache and
    /// what it built.
    func opened(_ source: ReaderSource, cache: URL, withMarks: Bool) async throws -> ReaderModel.OpenStats {
        let m = ReaderModel(source: source, cacheDir: cache, withMarks: withMarks)
        m.marks.backend = FixtureMarks()
        m.show(session: Self.conv)
        try await until { m.phase == .ready && m.whole && (m.stats.built == 0 || m.cacheWrites > 0) }
        if withMarks { for link in Self.markLinks { #expect(m.controller.offset(ofLink: link, inTurn: uid(2)) != nil, "\(link)") } }
        else { for link in Self.markLinks { #expect(m.controller.offset(ofLink: link, inTurn: uid(2)) == nil, "\(link)") } }
        return m.stats
    }

    @Test func theWarmerFillsTheWatchColumnsCacheOnlyWhenTheColumnsAreNative() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Marks", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 6, seed: 5))
        let source = FolderReaderSource(folder: try folder([conv]))
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("marks-warm-plain-\(UUID().uuidString)")
        let columns = FileManager.default.temporaryDirectory.appendingPathComponent("marks-warm-columns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: plain); try? FileManager.default.removeItem(at: columns) }
        // Watch columns are web views: only the Reader column's cache is warmed, and a column made later builds every turn.
        let first = CacheWarmer(source: source, dir: plain)
        await first.warm(sessions: [Self.conv], columns: false)
        #expect(await first.builtTurns == 6)
        let reader = try await opened(source, cache: plain, withMarks: true)
        #expect(reader.turns == 6 && reader.built == 0 && reader.cached == 6, "\(reader)")
        let cold = try await opened(source, cache: plain, withMarks: false)
        #expect(cold.turns == 6 && cold.built == 6, "\(cold)")
        // Watch columns become native: the columns' cache is warmed too, though the conversation's stamp has not moved, and only once.
        let warmer = CacheWarmer(source: source, dir: columns)
        await warmer.warm(sessions: [Self.conv], columns: false)
        await warmer.warm(sessions: [Self.conv], columns: true)
        await warmer.warm(sessions: [Self.conv], columns: true)
        #expect(await warmer.builtTurns == 12)
        let withMarks = try await opened(source, cache: columns, withMarks: true)
        let without = try await opened(source, cache: columns, withMarks: false)
        #expect(withMarks.built == 0 && withMarks.cached == 6 && without.built == 0 && without.cached == 6, "\(withMarks) \(without)")
        // The conversation on screen: its reader keeps the cache with the marks, and the columns' cache is still warmed for it.
        let screen = FileManager.default.temporaryDirectory.appendingPathComponent("marks-warm-screen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: screen) }
        let skipping = CacheWarmer(source: source, dir: screen)
        await skipping.warm(sessions: [Self.conv], skip: Self.conv, columns: false)
        #expect(await skipping.builtTurns == 0)
        await skipping.warm(sessions: [Self.conv], skip: Self.conv, columns: true)
        #expect(await skipping.builtTurns == 6)
        let screenWithout = try await opened(source, cache: screen, withMarks: false)
        let screenWith = try await opened(source, cache: screen, withMarks: true)
        #expect(screenWithout.built == 0 && screenWithout.cached == 6 && screenWith.built == 6, "\(screenWithout) \(screenWith)")
    }

    // MARK: A reader that follows another's marks (a Watch column, ROADMAP N140)

    /// A second reader on the same made-up conversation, its marks joined to the first's.
    func column(following r: (model: ReaderModel, marks: MarksModel, probe: MarksProbe, fixture: FixtureMarks), writer: @escaping () -> ReaderWriter? = { nil }) async throws -> ReaderModel {
        let m = ReaderModel(source: r.model.source, cacheDir: nil)
        m.marks.follow(r.marks, writer: writer)
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
        #endif
        m.show(session: Self.conv)
        try await until { m.phase == .ready && m.whole }
        return m
    }

    @Test func aFollowingReaderSharesTheStoreAndTheWritesSwitch() async throws {
        let r = try await rig()
        let c = try await column(following: r)
        try await until { c.marks.loaded }
        #expect(c.marks.canWrite)
        await c.marks.toggle(.pin, uid: uid(3), part: .reply)
        await r.marks.refresh()
        #expect(r.marks.isPinnedHere(MarksStore.key(uid(3), .reply)), "the column's pin is in the first reader's store")
        r.marks.writesEnabled = false
        #expect(!c.marks.canWrite)
        await c.marks.toggle(.pin, uid: uid(4), part: .reply)
        let writes = await r.fixture.writes[.pin]
        #expect(c.marks.notice?.text == MarksModel.writesOffText && writes == 1, "with writes off nothing is sent")
        r.marks.writesEnabled = true
        #expect(c.marks.canWrite)
    }

    @Test func aFollowingReaderWritesWithTheWriterItIsLentAtEachUse() async throws {
        let r = try await rig()
        r.marks.backend = nil  // the app's own routes: no stand-in, so a change needs a writer
        final class Lent { var writer: ReaderWriter? }
        let lent = Lent(), writer = FixtureReaderWriter()
        let c = try await column(following: r) { lent.writer }
        #expect(!c.marks.canWrite, "nothing to write with yet")
        lent.writer = writer
        #expect(c.marks.canWrite)
        await c.marks.toggle(.pin, uid: uid(3), part: .reply)
        let calls = await writer.calls.count
        #expect(calls == 1, "the pin went through the lent writer")
        lent.writer = nil
        #expect(!c.marks.canWrite)
    }

    @Test func aPinOfAnotherConversationIsHandedOnWhereThereIsSomewhereToHandIt() async throws {
        let other = "otherconv"
        let far = Mark(key: MarksStore.key(FakeReaderData.uid(other, 1), .message), conv: other, at: 1, stamp: 2)
        let r = try await rig(seeded: FixtureMarks(hidden: [far]), more: [.init(id: other, pane: "Other", exchanges: FakeReaderData.exchanges(id: other, turns: 4, seed: 6))])
        var handed: [String] = []
        r.marks.openElsewhere = { conv, uid, hidden in handed.append("\(conv) \(uid) \(hidden)"); return true }
        r.marks.togglePanel(.pins)
        r.marks.open(far)
        #expect(handed == ["\(other) \(far.uid) true"])
        #expect(r.model.session == Self.conv && !r.marks.showHidden && r.marks.panel == nil, "this reader keeps its conversation and its hidden parts")
        r.marks.open(Mark(key: MarksStore.key(uid(2), .reply), conv: Self.conv, at: 1, stamp: 2))
        #expect(handed.count == 1, "a pin of this conversation is gone to here")
        r.marks.openElsewhere = { _, _, _ in false }
        r.marks.open(far)
        #expect(r.marks.notice?.text == "That conversation cannot be opened from here." && r.model.session == Self.conv)
    }

    #if os(macOS)
    /// A Watch column is 300 pt at least and a panel stands 8 pt in from each side, so neither panel may need more than 284 pt.
    @Test func thePanelsFitTheNarrowestColumn() async throws {
        let r = try await rig()
        await r.marks.toggle(.pin, uid: uid(3), part: .reply)
        await r.marks.toggle(.queue, uid: uid(4), part: .reply)
        let room = CGSize(width: 284, height: 684)
        let pins = NSHostingController(rootView: PinsPanel(model: r.model, marks: r.marks)).sizeThatFits(in: room)
        let queue = NSHostingController(rootView: QueuePanel(model: r.model, marks: r.marks)).sizeThatFits(in: room)
        #expect(pins.width <= room.width && queue.width <= room.width, "pins need \(pins.width) pt, the queue \(queue.width) pt")
        #expect(r.marks.pinsHere.count == 1 && r.marks.queueHere.count == 1, "both panels had something to list")
    }
    #endif

    // MARK: A mark above the window (ROADMAP N180)

    /// A mark made on another device and read in the poll can land far above what is being read. The text under the window's top line stays where it was.
    @Test func marksFarAboveTheWindowLeaveTheTextUnderItsTopLineWhereItWas() async throws {
        let r = try await rig(turns: 800)
        let c = r.model.controller
        var moves: [String] = []
        for mid in [150, 400, 650] {
            c.scrollToTurn(uid: uid(mid)); c.settle()  // the window starts just above the turn, in the text of the one before it
            #expect(c.anchor()?.uid == uid(mid - 1), "the window's top line is in the turn before \(mid)")
            func below() -> [CGFloat] { [mid, mid + 1].map { c.turnTop(uid: uid($0)) ?? .nan } }
            /// Laying out the text can move it with no mark at all: it is measured only once it has stopped.
            func settled() -> [CGFloat] {
                var now = below()
                for _ in 0..<5 {
                    let was = now
                    c.settle()
                    now = below()
                    if zip(was, now).allSatisfy({ abs($0 - $1) < 0.5 }) { break }
                }
                return now
            }
            _ = settled()
            // Marks at the window and below it first, as in a conversation that has some already.
            await r.marks.toggle(.pin, uid: uid(mid), part: .reply)
            await r.marks.toggle(.hide, uid: uid(mid + 2), part: .message)
            await r.marks.toggle(.queue, uid: uid(mid + 30), part: .reply)
            c.settle()
            try await Task.sleep(nanoseconds: 1_100_000_000)  // the put-back goes on for a second
            let before = settled()
            await r.marks.toggle(.pin, uid: uid(mid - 40), part: .reply)
            await r.marks.toggle(.hide, uid: uid(mid - 2), part: .message)
            c.settle()
            try await Task.sleep(nanoseconds: 1_300_000_000)
            c.settle()
            let moved = zip(before, below()).map { abs($0 - $1) }.max() ?? .nan
            if !(moved < 1.5) { moves.append("turn \(mid): \(moved) pt") }
        }
        #expect(moves.isEmpty, "the text under the window's top line moved: \(moves)")
        #expect(r.marks.pinsHere.count == 6 && r.marks.hiddenHere.count == 6, "the marks were applied")
    }

    // MARK: The button in the text, the click and the polling

    @Test func aClickOnTheButtonInTheTextPinsThatTurn() async throws {
        let r = try await rig()
        let link = "conn-reader:turn?a=pin&v=reply"
        guard let at = r.model.controller.offset(ofLink: link, inTurn: uid(4)) else { Issue.record("no Pin button in the reply line"); return }
        #expect(r.model.controller.activate(link: link, atOffset: at))
        try await until { !r.marks.store.pins.isEmpty }
        #expect(r.marks.store.pins.map(\.key) == [uid(4) + ":reply"])
        // A button of another turn is not this one.
        #expect(r.model.controller.offset(ofLink: link, inTurn: uid(4), index: 1) == nil)
    }

    @Test func twoClicksOnTheSameButtonAtOnceSendOneChange() async throws {
        let r = try await rig()
        async let a: Void = r.marks.toggle(.pin, uid: uid(3), part: .reply)
        async let b: Void = r.marks.toggle(.pin, uid: uid(3), part: .reply)
        _ = await (a, b)
        #expect(await r.fixture.writes[.pin] == 1 && r.marks.store.pins.count == 1)
    }

    @Test func aTurnWhoseIdTheStoresDoNotTakeCannotBeMarkedAndIsToldSo() async throws {
        let ex: [[String: Any]] = [["uid": "x1", "input": "hello", "reply": "an answer", "at": 1_797_000_000.0, "reply_at": 1_797_000_050.0]]
        let dir = try folder([.init(id: Self.conv, pane: "Odd", exchanges: ex)])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.marks.backend = FixtureMarks()
        m.show(session: Self.conv)
        try await until { m.phase == .ready && m.whole }
        #expect(!m.controller.turnText("x1").contains("Pin"), "a turn with such an id shows no mark button")
        await m.marks.toggle(.pin, uid: "x1", part: .reply)
        #expect(m.marks.notice?.isError == true && m.marks.store.pins.isEmpty)
    }

    @Test func theReadEveryFewSecondsRunsOnlyWhileTheColumnIsOnScreen() async throws {
        let r = try await rig()
        r.marks.pollInterval = 0.05
        let start = r.probe.reads
        r.marks.setVisible(true)
        try await until { r.probe.reads >= start + 9 }
        #expect(r.probe.reads >= start + 9, "three reads a round, more than one round")
        r.marks.setVisible(false)
        try await Task.sleep(nanoseconds: 150_000_000)
        let stopped = r.probe.reads
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(r.probe.reads == stopped, "no read after the column is hidden")
    }

    @Test func theNoticeGoesAwayByItself() async throws {
        let r = try await rig()
        r.marks.noticeSeconds = 0.1
        await r.marks.toggle(.hide, uid: uid(3), part: .message)
        #expect(r.marks.notice != nil)
        try await until { r.marks.notice == nil }
        #expect(r.marks.notice == nil)
    }

    // MARK: Going to a mark

    @Test func aPinInAnotherConversationOpensThatConversationAtTheTurn() async throws {
        let other = FakeReaderData.Conversation(id: "elsewhere", pane: "Elsewhere", exchanges: FakeReaderData.exchanges(id: "elsewhere", turns: 8, seed: 9))
        let pin = Mark(key: FakeReaderData.uid("elsewhere", 5) + ":reply", conv: "elsewhere", at: 1, stamp: 2)
        let r = try await rig(seeded: FixtureMarks(pins: [pin]), more: [other])
        #expect(r.marks.pinsHere.isEmpty && r.marks.store.pins.count == 1)
        #expect(r.model.headerPillState.pins == 1, "the header counts every conversation's pins")
        r.marks.open(pin)
        try await until { r.model.entry?.id == "elsewhere" && r.model.phase == .ready && r.model.whole }
        #expect(r.model.entry?.id == "elsewhere" && !r.model.pinMissed && r.marks.pinsHere.count == 1)
    }

    @Test func aPinOfAPartHiddenInAnotherConversationShowsTheHiddenFirst() async throws {
        let other = FakeReaderData.Conversation(id: "elsewhere", pane: "Elsewhere", exchanges: FakeReaderData.exchanges(id: "elsewhere", turns: 8, seed: 9))
        let target = FakeReaderData.uid("elsewhere", 5)
        let pin = Mark(key: target + ":reply", conv: "elsewhere", at: 1, stamp: 2)
        let r = try await rig(seeded: FixtureMarks(pins: [pin], hidden: [Mark(key: target + ":reply", conv: "elsewhere", at: 1, stamp: 3)]), more: [other])
        #expect(!r.marks.showHidden && r.marks.hiddenHere.isEmpty)
        r.marks.open(pin)
        try await until { r.model.entry?.id == "elsewhere" && r.model.phase == .ready && r.model.whole }
        #expect(r.marks.showHidden && r.model.openKeys(of: target).contains("hiddenshown:reply"))
        #expect(r.model.controller.turnText(target).contains("Step 5"), "the pinned reply is drawn")
    }

    @Test func goingToAHiddenPartShowsTheHiddenFirst() async throws {
        let hidden = Mark(key: uid(5) + ":reply", conv: Self.conv, at: 1, stamp: 2)
        let r = try await rig(seeded: FixtureMarks(hidden: [hidden]))
        #expect(!r.marks.showHidden)
        r.marks.open(hidden)
        #expect(r.marks.showHidden && text(r.model, 5).contains("Step 5"))
    }

    @Test func aMarkKeptUnderAnotherConversationDoesNotReachATurnWithTheSameId() async throws {
        let elsewhere = [Mark(key: uid(3) + ":reply", conv: "someone-else", at: 1, stamp: 2)]
        let r = try await rig(seeded: FixtureMarks(pins: elsewhere, hidden: [Mark(key: uid(4) + ":in", conv: "someone-else", at: 1, stamp: 2)]))
        #expect(r.marks.store.pins.count == 1 && r.model.openKeys(of: uid(3)).isEmpty && r.model.openKeys(of: uid(4)).isEmpty && !r.model.isHidden(uid(4), "message"))
        let words = try #require(r.model.turn(uid(4))).message
        #expect(text(r.model, 4).contains(words))
        // Pinning the same turn here is this conversation's own pin (the stand-in, like the store, holds a key once).
        #expect(!r.marks.isPinnedHere(uid(3) + ":reply"))
    }

    @Test func theHeaderCountsAreThoseOfTheConversationOnScreen() async throws {
        let marks = [Mark(key: uid(1) + ":in", conv: Self.conv, at: 1, stamp: 2), Mark(key: "zzzzzzzz9:in", conv: "someone-else", at: 1, stamp: 2)]
        let r = try await rig(seeded: FixtureMarks(pins: marks, hidden: [Mark(key: uid(2) + ":reply", conv: Self.conv, at: 1, stamp: 2)]))
        #expect(r.marks.store.pins.count == 2 && r.marks.pinsHere.count == 1 && r.marks.hiddenHere.count == 1 && r.marks.queueHere.isEmpty)
        #expect(r.marks.conversationIDs == [Self.conv])
    }
}
