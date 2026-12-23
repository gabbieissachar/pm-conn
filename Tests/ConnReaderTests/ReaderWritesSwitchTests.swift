import Testing
import Foundation
@testable import ConnReader

/// The live writes switch (slice Q1): one call builds or drops the writer and the bar's sender together, and every part that holds the writer follows: the bar, the marks, the star and the
/// answer sheet. The badge's four words and the words of the off state are tested here too. Nothing here reaches a network: the kit holds the stand-ins that send nothing.
@MainActor @Suite("Native reader: the writes switch") struct ReaderWritesSwitchTests {
    static let conv = FakeReaderData.navigationSession

    /// A maker that counts what it builds, so a test can tell a rebuild from a kept writer.
    final class Maker {
        var built: [WritesKit] = []
        var refuse = false
        func make() -> WritesKit? {
            if refuse { return nil }
            let kit = WritesKit(writer: FixtureReaderWriter(), sender: FixtureSender())
            built.append(kit)
            return kit
        }
    }

    func folder(_ conversations: [FakeReaderData.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-writes-switch-\(UUID().uuidString)")
        try FakeReaderData.write(conversations, to: dir)
        return dir
    }

    func until(_ done: () -> Bool) async { for _ in 0..<4000 where !done() { try? await Task.sleep(nanoseconds: 5_000_000) } }

    /// A reader on a made-up conversation with a bar, as the app builds one, with writes on through the maker (the launch's own first state, which saves nothing).
    func rig(on: Bool = true) async throws -> (model: ReaderModel, maker: Maker, changes: Box) {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 4, seed: 9))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        let maker = Maker()
        let changes = Box()
        m.writesMaker = { maker.make() }
        m.onWritesChanged = { changes.values.append($0) }
        m.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: nil, gate: OpenSendGate())
        m.show(session: Self.conv)
        await until { m.phase == .ready && m.whole }
        if on { #expect(m.setWrites(true, saving: false)) }
        return (m, maker, changes)
    }

    final class Box { var values: [Bool] = [] }

    // MARK: One call, every part

    @Test func turningWritesOnBuildsTheWriterAndTheSenderTogetherAndTellsTheApp() async throws {
        let (m, maker, changes) = try await rig(on: false)
        #expect(m.writer == nil && m.bar?.sender == nil && !m.canWrite && !m.marks.canWrite && !m.canStar)
        #expect(m.setWrites(true))
        #expect(m.writer != nil && m.bar?.sender != nil && m.canWrite && m.marks.writesEnabled && m.canStar)
        #expect(maker.built.count == 1 && (m.writer as AnyObject) === (maker.built[0].writer as AnyObject) && (m.bar?.sender as AnyObject) === (maker.built[0].sender as AnyObject))
        #expect(changes.values == [true])
        #expect(m.setWrites(true) && maker.built.count == 1 && changes.values == [true], "already on: nothing is rebuilt and nobody is told again")
    }

    @Test func theLaunchsOwnFirstStateSavesNothing() async throws {
        let (m, _, changes) = try await rig(on: true)
        #expect(m.canWrite && changes.values.isEmpty, "saving: false")
    }

    @Test func turningWritesOffDropsEveryPartThatHoldsTheWriter() async throws {
        let (m, _, changes) = try await rig()
        let w = m.writer as? FixtureReaderWriter
        #expect(m.setWrites(false))
        #expect(m.writer == nil && m.bar?.sender == nil && !m.canWrite && changes.values == [false])
        // The star, the marks and the bar each say the one sentence, and none posts.
        #expect(!m.canStar && m.starDisabledReason == WritesWords.controlOff)
        #expect(!m.marks.canWrite && !m.marks.writesEnabled)
        await m.toggleStar()
        await m.marks.toggle(.pin, uid: FakeReaderData.uid(Self.conv, 1), part: .reply)
        #expect(m.marks.notice?.text == WritesWords.controlOff && m.marks.notice?.isError == true)
        #expect(await w?.calls.isEmpty == true)
        #expect(m.bar?.disabledReason == WritesWords.barOff)
        m.answerSheet.useStorage(SheetPickStorage(defaults: UserDefaults(suiteName: "dev.local.conn.test.writesswitch") ?? .standard))
        #expect(m.answerSheet.sendReason == WritesWords.controlOff)
    }

    @Test func aMarksBackendStandInIsKeptButItsControlsStillSayWritesAreOff() async throws {
        // A fixture launch and the iPhone app keep their marks in memory through a backend; the switch turns the controls off all the same.
        let (m, _, _) = try await rig()
        m.marks.backend = FakeReaderData.marksSeeded()
        #expect(m.marks.canWrite)
        m.setWrites(false)
        #expect(!m.marks.canWrite && m.marks.backend != nil, "the backend stays, so turning writes on brings the seeded marks back")
        m.setWrites(true)
        #expect(m.marks.canWrite)
    }

    @Test func aMakerThatRefusesLeavesWritesOffAndSaysSo() async throws {
        let (m, maker, changes) = try await rig(on: false)
        maker.refuse = true
        #expect(m.setWrites(true) == false)
        #expect(m.writer == nil && m.bar?.sender == nil && !m.canWrite && changes.values.isEmpty, "a scripted launch that is not a fixture launch never gets a real writer")
        #expect(m.setWrites(false), "off is always possible")
    }

    @Test func aModelWithoutAMakerFollowsItsBarAndCannotTurnItselfOn() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 2, seed: 9))
        let column = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil, withMarks: false)
        let readerBar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender())
        column.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: nil)
        column.bar?.followSender(of: readerBar)
        #expect(column.canWrite && column.writer == nil, "its bar sends through the Reader column's sender")
        readerBar.sender = nil
        #expect(!column.canWrite)
        #expect(column.setWrites(true) == false && column.setWrites(false), "no maker: it only reports whether it stands as asked")
        #expect(column.bar?.onTurnOn != nil, "the bar's own Turn on hook is set by the model unless the app set another")
    }

    // MARK: The bar across the switch

    @Test func theBarGoesFromOffToOnWithoutLosingTheDraft() async throws {
        let (m, _, _) = try await rig(on: false)
        let bar = try #require(m.bar)
        #expect(bar.boxEnabled && bar.writesOff && bar.canTurnOn)
        bar.text = "a draft typed while writes were off"
        bar.turnOn()
        #expect(!bar.writesOff && bar.text == "a draft typed while writes were off" && bar.canSend && m.canWrite)
        m.setWrites(false)
        #expect(bar.text == "a draft typed while writes were off" && !bar.canSend && bar.boxEnabled)
    }

    @Test func aMessageInItsWindowIsNotSentWhenWritesGoOffThroughTheModelAndTheWindowEndsAtOnce() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 4, seed: 9))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        let maker = Maker()
        m.writesMaker = { maker.make() }
        let clock = ManualClock()
        let bar = MessageBarModel(clock: clock, drafts: DraftStore(storage: MemoryDraftStorage(), now: { clock.time }), sender: nil, gate: OpenSendGate())
        m.bar = bar
        m.show(session: Self.conv)
        await until { m.phase == .ready && m.whole }
        #expect(m.setWrites(true, saving: false))
        bar.text = "hold this"
        bar.press()
        #expect(bar.heldHere && bar.dockSay() != nil)
        #expect(m.setWrites(false), "the model's own switch, the call the menu, Settings and Turn on end in")
        #expect(!bar.isHeld && !bar.heldHere && bar.dockSay() == nil, "the window ends at once, not a countdown to the same failure")
        #expect(bar.text == "hold this" && bar.resultText == WritesWords.heldAndOff && bar.boxEnabled)
        clock.advance(10)
        #expect(!bar.flight && bar.text == "hold this")
        #expect(await (maker.built[0].sender as? FixtureSender)?.calls.isEmpty == true, "nothing reached the sender")
    }

    @Test func aTurnOnTheLaunchRefusesLeavesWritesOffAndTheBarSaysWhy() async throws {
        let (m, maker, changes) = try await rig(on: false)
        maker.refuse = true
        m.bar?.turnOn()
        #expect(m.writer == nil && !m.canWrite && changes.values.isEmpty)
        #expect(m.bar?.resultText == WritesWords.cannotTurnOn, "a dead button would say nothing: the bar says a scripted launch cannot")
        #expect(!WritesWords.cannotTurnOn.contains("\u{2014}"))
    }

    @Test func aReaderWithNoConversationStillAsksTheIndexSoTheBadgeIsTrue() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 2, seed: 9))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        #expect(m.connecting)
        m.show(session: nil)
        await until { !m.connecting }
        #expect(!m.connecting && !m.badgeOffline && m.phase == .missing && m.conversations.count == 1, "no conversation open, and the badge no longer says connecting")
        let down = ReaderModel(source: FolderReaderSource(folder: FileManager.default.temporaryDirectory.appendingPathComponent("conn-no-such-folder-\(UUID().uuidString)")), cacheDir: nil)
        down.show(session: nil)
        await until { down.badgeOffline }
        #expect(down.badgeOffline, "a dead reader says offline even with no conversation open")
    }

    @Test func aSendAlreadyOnItsWayIsNotTouchedByTheSwitch() async throws {
        let clock = ManualClock()
        let sent = FixtureSender()
        let bar = MessageBarModel(clock: clock, drafts: DraftStore(storage: MemoryDraftStorage(), now: { clock.time }), sender: sent, gate: OpenSendGate())
        bar.setConversation(BarFixtures.entry())
        bar.text = "already leaving"
        bar.press()
        clock.advance(5)
        #expect(bar.flight)
        bar.sender = nil
        try await BarFixtures.settle(bar)
        #expect(await sent.calls.map(\.text) == ["already leaving"], "the request that started with the sender it had finishes with it")
    }

    // MARK: The badge

    @Test func theBadgeSaysTheFourWordsInThePagesOrder() {
        #expect(ReaderBadge.word(canWrite: true, syncFailing: false, connecting: false) == "live")
        #expect(ReaderBadge.word(canWrite: false, syncFailing: false, connecting: false) == "read-only")
        #expect(ReaderBadge.word(canWrite: true, syncFailing: true, connecting: false) == "offline")
        #expect(ReaderBadge.word(canWrite: true, syncFailing: false, connecting: true) == "connecting")
        // The page's order: read-only beats offline beats connecting.
        #expect(ReaderBadge.word(canWrite: false, syncFailing: true, connecting: true) == "read-only")
        #expect(ReaderBadge.word(canWrite: true, syncFailing: true, connecting: true) == "offline")
        for w in ["live", "read-only", "offline", "connecting"] { #expect(ReaderBadge.isOn(w) == (w == "live"), "green only for live: \(w)") }
        #expect(ReaderBadge.tooltip(canWrite: true) == "Refreshes itself, follows Herdr and can send replies")
        #expect(ReaderBadge.tooltip(canWrite: false) == WritesWords.controlOff)
    }

    @Test func theModelFeedsTheBadge() async throws {
        let conv = FakeReaderData.Conversation(id: Self.conv, pane: "Atlas", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: 2, seed: 9))
        let m = ReaderModel(source: FolderReaderSource(folder: try folder([conv])), cacheDir: nil)
        #expect(m.connecting && !m.badgeOffline, "before the first answer")
        m.show(session: Self.conv)
        await until { m.phase == .ready }
        #expect(!m.connecting && !m.badgeOffline)
        let failing = ReaderModel(source: FolderReaderSource(folder: FileManager.default.temporaryDirectory.appendingPathComponent("conn-no-such-folder-\(UUID().uuidString)")), cacheDir: nil)
        failing.show(session: Self.conv)
        await until { if case .failed = failing.phase { return true }; return false }
        #expect(failing.badgeOffline && failing.connecting, "a read that fails says offline (the badge's order puts offline before connecting)")
        #expect(ReaderBadge.word(canWrite: true, syncFailing: failing.badgeOffline, connecting: failing.connecting) == "offline")
    }

    @Test func theStateWordsAreThePagesNotTheSidebars() {
        #expect(StateWords.line("working") == "working" && StateWords.line("blocked") == "waiting for you" && StateWords.line("done") == "done" && StateWords.line("idle") == "idle")
        #expect(StateWords.line("unknown") == "unknown" && StateWords.line("surprise") == "unknown" && StateWords.line(nil) == nil)
    }

    @Test func theOffWordsAreOneSentencePerKindOfControl() {
        #expect(WritesWords.barOff == "Sending is off in the native reader")
        #expect(WritesWords.controlOff == "Writes are off in the native reader. Turn them on to send, star, pin, hide or queue.")
        #expect(WritesWords.turnOn == "Turn on")
        #expect(MarksModel.writesOffText == WritesWords.controlOff)
        for text in [WritesWords.barOff, WritesWords.controlOff, WritesWords.heldAndOff] { #expect(!text.contains("\u{2014}") && !text.contains("writes setting")) }
        #expect(ReaderWriteError.writesOff.plain == WritesWords.controlOff)
    }
}
