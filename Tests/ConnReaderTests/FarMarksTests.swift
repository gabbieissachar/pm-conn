import Testing
import Foundation
@testable import ConnReader

/// The stand-in stores, keeping every change sent to them.
final class MarksRecorder: MarksBackend, @unchecked Sendable {
    let inner: FixtureMarks
    private let lock = NSLock()
    private var _writes: [(kind: MarkKind, body: [String: String])] = []
    init(_ inner: FixtureMarks = FixtureMarks()) { self.inner = inner }
    /// Every change, with its body's words (`at` left out).
    var writes: [(kind: MarkKind, body: [String: String])] { lock.withLock { _writes } }
    func read(_ kind: MarkKind) async throws -> Data { try await inner.read(kind) }
    func write(_ kind: MarkKind, _ body: [String: Any]) async throws -> Data {
        let words = body.compactMapValues { $0 as? String }
        lock.withLock { _writes.append((kind, words)) }
        return try await inner.write(kind, body)
    }
    func stars() async throws -> Data { try await inner.stars() }
}

/// A stars read that is answered, with no star at all, only when the test lets it.
final class SlowStars: MarksBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    var asked: Bool { lock.withLock { waiting != nil } }
    func release() { lock.withLock { let w = waiting; waiting = nil; return w }?.resume() }
    func read(_ kind: MarkKind) async throws -> Data { throw MarksError.noRoutes }
    func write(_ kind: MarkKind, _ body: [String: Any]) async throws -> Data { throw MarksError.noRoutes }
    func stars() async throws -> Data {
        await withCheckedContinuation { c in lock.withLock { waiting = c } }
        return Data(#"{"stars":[]}"#.utf8)
    }
}

/// Stars, pins, hidden parts and the queue of another machine's conversation (multi-machine slice X2): each change goes to the machine that keeps
/// it and to the conversation it was made on. Made-up conversations, stand-in stores and a stand-in writer: nothing leaves the test.
@Suite("Native reader: marks on other machines", .serialized) @MainActor struct FarMarksTests {
    typealias FX = FakeReaderData
    nonisolated static let localID = "00000000-0000-4000-8000-00000000fa0a"
    nonisolated static let oldID = "00000000-0000-4000-8000-00000000fa04"

    static var local: FX.Conversation {
        .init(id: localID, pane: "here-review", exchanges: FX.farExchanges(id: localID), entryFields: ["pane": ["label": "here-review", "live": true]])
    }

    /// A conversation on the machine that needs an update.
    static var old: FX.Conversation { .init(id: oldID, pane: "far-old", exchanges: FX.exchanges(id: oldID, turns: 3, seed: 9), machine: FX.farOldMachine) }

    func folder(_ machines: [[String: Any]] = FX.fixtureMachines(), extra: [FX.Conversation] = []) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("far-marks-\(UUID().uuidString)")
        try FX.write([Self.local, Self.old] + FX.farConversations() + extra, to: dir, machines: machines)
        return dir
    }

    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    struct Rig { let model: ReaderModel; let marks: MarksModel; let backend: MarksRecorder; let writer: FixtureReaderWriter }

    func rig(_ session: String = FX.farSession, seeded: FixtureMarks = FixtureMarks(), folder: URL? = nil,
             writer: FixtureReaderWriter = FixtureReaderWriter()) async throws -> Rig {
        let backend = MarksRecorder(seeded)
        let m = ReaderModel(source: FolderReaderSource(folder: try folder ?? self.folder()), cacheDir: nil)
        m.writer = writer
        m.marks.backend = backend
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: session)
        try await until { m.phase == .ready && m.whole && m.session == session && m.marks.loaded }
        return Rig(model: m, marks: m.marks, backend: backend, writer: writer)
    }

    func go(_ m: ReaderModel, _ session: String) async throws {
        m.show(session: session)
        try await until { m.phase == .ready && m.whole && m.session == session }
    }

    func uid(_ session: String, _ n: Int = 0) -> String { FX.uid(session, n) }
    func key(_ session: String, _ n: Int = 0, _ part: MarkPart = .reply) -> String { MarksStore.key(uid(session, n), part) }
    func mark(_ session: String, _ n: Int = 0, conv: String? = nil, machine: String? = nil) -> Mark {
        Mark(key: key(session, n), conv: conv ?? session, at: 1, stamp: 2, machine: machine)
    }

    // MARK: The buttons that came with the Sheet work

    /// The Sheet mark is kept on this Mac, so a far reply has no such button, while the same reply in a conversation of this Mac has it.
    /// "Comment on this" only points the bar, as Reply does, so it works on a far reply and the message goes to that conversation.
    @Test func aFarReplyHasNoSheetMarkAndItsCommentGoesToItsOwnConversation() async throws {
        let sheet = "conn-reader:turn?a=\(SheetFix.action)"
        let r = try await rig(Self.localID)
        let sender = FixtureSender()
        await sender.answerFar { _ in FarBarTests.delivered }
        let (bar, clock) = BarFixtures.bar(sender: sender, entry: nil)
        r.model.bar = bar
        r.model.controller.settle()
        #expect(r.model.controller.linkCount(prefix: sheet, inTurn: uid(Self.localID, 1)) == 1, "the reply that asks has it here")
        try await go(r.model, FX.farSession)
        r.model.controller.settle()
        #expect(r.model.controller.turnStart(uid(FX.farSession, 1)) != nil)
        #expect(r.model.controller.linkCount(prefix: sheet, inTurn: uid(FX.farSession, 1)) == 0)
        let words = (r.model.controller.storage.string as NSString).range(of: "The checks pass")
        try #require(words.location != NSNotFound)
        r.model.controller.selectedRange = words
        #expect(r.model.controller.commentOnSelection())
        let pointer = try #require(bar.target?.pointer)
        bar.text = "which checks?"
        bar.press()
        clock.advance(5)
        try await BarFixtures.settle(bar)
        let calls = await sender.farCalls
        #expect(calls.count == 1 && calls.first?.machine == FX.farUpMachine && calls.first?.session == FX.farSession)
        #expect(!pointer.isEmpty && calls.first?.text.hasPrefix(pointer) == true && calls.first?.text.hasSuffix("which checks?") == true, "\(calls.first?.text ?? "none")")
        #expect(await sender.calls.isEmpty, "nothing goes to this Mac's route")
    }

    @Test func aFarConversationReadAgainStaysItsMachines() async throws {
        let r = try await rig()
        #expect(await r.model.readAgain())
        r.model.controller.settle()
        let turns = r.model.controller.uids.compactMap { r.model.turn($0) }
        #expect(!turns.isEmpty)
        #expect(turns.allSatisfy { $0.machine == FX.farUpMachine })
        #expect(turns.allSatisfy { r.model.controller.linkCount(prefix: "conn-reader:turn?a=\(SheetFix.action)", inTurn: $0.uid) == 0 }, "no Sheet mark")
        // The answer sheet's button is on the one reply that has a sheet.
        #expect(turns.filter { r.model.controller.linkCount(prefix: "conn-reader:turn?a=sheet", inTurn: $0.uid) > 0 }.map(\.uid) == [uid(FX.farSession, 1)])
    }

    // MARK: A new mark

    @Test func aPinAndAHideNameTheConversationsMachineAndTheQueueStaysHere() async throws {
        let r = try await rig()
        let turn = uid(FX.farSession)
        await r.marks.toggle(.pin, uid: turn, part: .reply)
        await r.marks.toggle(.hide, uid: turn, part: .reply)
        await r.marks.toggle(.queue, uid: turn, part: .reply)
        let writes = r.backend.writes
        #expect(writes.map(\.kind) == [.pin, .hide, .queue])
        #expect(writes[0].body["op"] == "pin" && writes[0].body["machine"] == FX.farUpMachine && writes[0].body["conv"] == FX.farSession && writes[0].body["key"] == key(FX.farSession))
        #expect(writes[1].body["op"] == "hide" && writes[1].body["machine"] == FX.farUpMachine && writes[1].body["conv"] == FX.farSession)
        #expect(writes[2].body["op"] == "add" && writes[2].body["machine"] == nil && writes[2].body["conv"] == FX.farSession)
        #expect(r.marks.pinsHere.map(\.machine) == [FX.farUpMachine] && r.marks.hiddenHere.map(\.machine) == [FX.farUpMachine] && r.marks.queueHere.count == 1)
        // The turn on screen says so: the hidden reply is left out, and on show it offers Show again, Unpin and Done.
        r.model.controller.settle()
        #expect(!r.model.controller.turnText(turn).spaced.contains("The checks pass"))
        r.marks.setShowHidden(true)
        r.model.controller.settle()
        let drawn = r.model.controller.turnText(turn).spaced
        #expect(drawn.contains("Show again") && drawn.contains("Pinned") && drawn.contains("Done"), "\(drawn)")
        // Nothing of it is this Mac's conversation's.
        try await go(r.model, Self.localID)
        #expect(r.marks.pinsHere.isEmpty && r.marks.hiddenHere.isEmpty && r.marks.queueHere.isEmpty)
    }

    @Test func aMarkOnThisMacsConversationNamesNoMachine() async throws {
        let r = try await rig(Self.localID)
        let turn = uid(Self.localID)
        await r.marks.toggle(.pin, uid: turn, part: .reply)
        await r.marks.toggle(.hide, uid: turn, part: .reply)
        await r.marks.toggle(.queue, uid: turn, part: .reply)
        #expect(r.backend.writes.count == 3 && r.backend.writes.allSatisfy { $0.body["machine"] == nil && $0.body["conv"] == Self.localID })
    }

    @Test func anotherMachinesMarkDoesNotCountForAConversationThatIsNotIts() async throws {
        // Two marks that name a conversation and a machine that is not the conversation's own.
        let seeded = FixtureMarks(pins: [mark(Self.localID, machine: FX.farUpMachine), mark(FX.farSession, machine: FX.farDownMachine)],
                                  hidden: [mark(Self.localID, machine: FX.farUpMachine), mark(FX.farSession, machine: FX.farDownMachine)])
        let r = try await rig(Self.localID, seeded: seeded)
        #expect(r.marks.store.pins.count == 2 && r.marks.pinsHere.isEmpty && r.marks.hiddenHere.isEmpty)
        #expect(!r.model.controller.turnText(uid(Self.localID)).spaced.contains("Unpin"))
        // A click here is a new local mark, not a change of the far one.
        await r.marks.toggle(.pin, uid: uid(Self.localID), part: .reply)
        #expect(r.backend.writes.last?.body["op"] == "pin" && r.backend.writes.last?.body["machine"] == nil)
        try await go(r.model, FX.farSession)
        #expect(r.marks.pinsHere.isEmpty && r.marks.hiddenHere.isEmpty)
    }

    // MARK: A change of a mark that is there

    @Test func aMarkIsTakenOffWhereItIsKept() async throws {
        // A pin of this Mac's on a far conversation's turn (made on the web page before the machines header, or by an older app).
        let r = try await rig(seeded: FixtureMarks(pins: [mark(FX.farSession)]))
        let turn = uid(FX.farSession)
        await r.marks.toggle(.pin, uid: turn, part: .reply)
        #expect(r.backend.writes.last?.body["op"] == "unpin" && r.backend.writes.last?.body["machine"] == nil)
        // With none left, the next one is the conversation's machine's, and it is taken off there.
        await r.marks.toggle(.pin, uid: turn, part: .reply)
        #expect(r.backend.writes.last?.body["op"] == "pin" && r.backend.writes.last?.body["machine"] == FX.farUpMachine)
        await r.marks.toggle(.pin, uid: turn, part: .reply)
        #expect(r.backend.writes.last?.body["op"] == "unpin" && r.backend.writes.last?.body["machine"] == FX.farUpMachine && r.marks.pinsHere.isEmpty)
    }

    @Test func showAgainTakesOffThisMacsCopyAndTheFarOne() async throws {
        let r = try await rig(seeded: FixtureMarks(hidden: [mark(FX.farSession), mark(FX.farSession, machine: FX.farUpMachine)]))
        #expect(r.marks.hiddenHere.count == 2)
        await r.marks.toggle(.hide, uid: uid(FX.farSession), part: .reply)
        let writes = r.backend.writes
        #expect(writes.count == 2 && writes.allSatisfy { $0.body["op"] == "unhide" })
        #expect(Set(writes.map { $0.body["machine"] ?? "here" }) == ["here", FX.farUpMachine])
        #expect(r.marks.hiddenHere.isEmpty)
    }

    @Test func anUndoPressedOnAnotherConversationStillGoesToItsOwnMachine() async throws {
        let r = try await rig()
        await r.marks.toggle(.hide, uid: uid(FX.farSession), part: .reply)
        #expect(r.marks.notice?.undoLabel == "Undo")
        try await go(r.model, Self.localID)
        r.marks.undoNotice()
        try await until { r.backend.writes.count == 2 }
        #expect(r.backend.writes[1].body["op"] == "unhide" && r.backend.writes[1].body["machine"] == FX.farUpMachine && r.backend.writes[1].body["key"] == key(FX.farSession))
    }

    @Test func thePinPanelChangesAPinOnItsOwnMachine() async throws {
        let r = try await rig(seeded: FixtureMarks(pins: [mark(FX.farSession, machine: FX.farUpMachine)]))
        // The panel over every conversation, opened from this Mac's.
        try await go(r.model, Self.localID)
        let pin = try #require(r.marks.store.pins.first)
        #expect(await r.marks.describe(pin, "the notes"))
        await r.marks.unpin(pin)
        #expect(r.backend.writes.map { $0.body["op"] } == ["describe", "unpin"] && r.backend.writes.allSatisfy { $0.body["machine"] == FX.farUpMachine })
        #expect(r.marks.store.pins.isEmpty)
    }

    @Test func aFarPinOpensItsOwnConversation() async throws {
        let r = try await rig(seeded: FixtureMarks(pins: [mark(FX.farSession, machine: FX.farUpMachine)]))
        try await go(r.model, Self.localID)
        r.marks.open(try #require(r.marks.store.pins.first))
        try await until { r.model.phase == .ready && r.model.session == FX.farSession }
        #expect(r.model.farMachine == FX.farUpMachine)
    }

    // MARK: A machine that cannot take a change

    @Test(arguments: [
        (FX.farDownSession, "lab-2 is not reachable since ", ", so a pin cannot change now.", ", so what is hidden cannot change now."),
        (FarMarksTests.oldID, "lab-3 needs an update before ", "a pin can change there.", "what is hidden can change there."),
    ])
    func aMachineThatCannotTakeAChangeIsNotSentOne(session: String, start: String, pinEnd: String, hideEnd: String) async throws {
        let r = try await rig(session)
        let turn = uid(session)
        // The buttons are there all the same.
        let links = TurnTextMaker.make(try #require(r.model.turn(turn)), buttons: ReaderModel.turnButtons(withMarks: true)).links
        #expect(links.contains { $0.contains("a=pin") } && links.contains { $0.contains("a=hide") })
        for (kind, end) in [(MarkKind.pin, pinEnd), (.hide, hideEnd)] {
            await r.marks.toggle(kind, uid: turn, part: .reply)
            let said = r.marks.notice?.text ?? ""
            #expect(said.hasPrefix(start) && said.hasSuffix(end) && r.marks.notice?.isError == true, "\(said)")
        }
        #expect(r.backend.writes.isEmpty, "nothing was sent")
        // The queue is this Mac's: it needs no other machine to answer.
        await r.marks.toggle(.queue, uid: turn, part: .reply)
        #expect(r.backend.writes.map(\.kind) == [.queue] && r.backend.writes[0].body["machine"] == nil && r.marks.queueHere.count == 1)
        await r.marks.done(key(session))
        #expect(r.marks.queueHere.isEmpty)
    }

    @Test func aMachineWithAnOlderCopyIsSaidToBeOne() async throws {
        var machines = FX.fixtureMachines()
        machines[1]["caps"] = ["send", "upload", "files"]
        let r = try await rig(folder: try folder(machines))
        await r.marks.toggle(.pin, uid: uid(FX.farSession), part: .reply)
        #expect(r.marks.notice?.text == "lab-1's copy of the node is older than this one and cannot keep a pin yet: copy it again.")
        #expect(r.backend.writes.isEmpty)
    }

    @Test func aMarkOfAMachineThatIsDownIsNotTakenOffAndSaysWhy() async throws {
        let r = try await rig(FX.farDownSession, seeded: FixtureMarks(pins: [mark(FX.farDownSession, machine: FX.farDownMachine)], hidden: [mark(FX.farDownSession, 1, machine: FX.farDownMachine)]))
        await r.marks.toggle(.pin, uid: uid(FX.farDownSession), part: .reply)
        await r.marks.toggle(.hide, uid: uid(FX.farDownSession, 1), part: .reply)
        let pin = try #require(r.marks.pinsHere.first)
        await r.marks.unpin(pin)
        #expect(await r.marks.describe(pin, "x") == false)
        #expect(r.backend.writes.isEmpty && r.marks.pinsHere.count == 1 && r.marks.hiddenHere.count == 1)
        #expect(r.marks.notice?.text.hasPrefix("lab-2 is not reachable since ") == true)
    }

    // MARK: Each machine's own count

    @Test func thePinsOfOneMachineDoNotFillAnothers() async throws {
        let full = (0..<MarksStore.maxPins).map { Mark(key: MarksStore.key("filler-\($0)", .reply), conv: "other", at: 1, stamp: 1) }
        let here = try await rig(seeded: FixtureMarks(pins: full))
        #expect(here.marks.store.pins.count == MarksStore.maxPins)
        await here.marks.toggle(.pin, uid: uid(FX.farSession), part: .reply)
        #expect(here.backend.writes.last?.body["machine"] == FX.farUpMachine && here.marks.pinsHere.count == 1)
        let far = full.map { Mark(key: $0.key, conv: $0.conv, at: 1, stamp: 1, machine: FX.farUpMachine) }
        let there = try await rig(seeded: FixtureMarks(pins: far))
        await there.marks.toggle(.pin, uid: uid(FX.farSession), part: .reply)
        #expect(there.backend.writes.isEmpty && there.marks.notice?.text == "There are \(MarksStore.maxPins) pins already: unpin some first.")
        try await go(there.model, Self.localID)
        await there.marks.toggle(.pin, uid: uid(Self.localID), part: .reply)
        #expect(there.backend.writes.count == 1 && there.marks.pinsHere.count == 1)
    }

    // MARK: The star

    nonisolated static func stars(_ list: [[String: Any]]) -> ReaderReply {
        ReaderReply(status: 200, body: (try? JSONSerialization.data(withJSONObject: ["status": "ok", "rev": 2, "stars": list])) ?? Data())
    }

    @Test func aFarStarNamesItsMachineAndStaysInTheListTheAppGivesAgain() async throws {
        // The reader answers with every star, in its own order: this Mac's two the other way round from the app's.
        let writer = FixtureReaderWriter { _, body in
            var list: [[String: Any]] = [["conv": "here-b", "starred": 3.0], ["conv": "here-a", "starred": 2.0]]
            if body["op"] as? String == "star" { list.append(["conv": FX.farSession, "starred": 9.0, "machine": FX.farUpMachine]) }
            return Self.stars(list)
        }
        let r = try await rig(writer: writer)
        r.model.setStarred(["here-a", "here-b"])
        #expect(r.model.canStar && !r.model.isStarred && r.model.starRefusal == nil)
        await r.model.toggleStar()
        var sent = try #require(await writer.calls.last?.json)
        #expect(sent["op"] as? String == "star" && sent["conv"] as? String == FX.farSession && sent["machine"] as? String == FX.farUpMachine)
        #expect(r.model.isStarred && r.model.starredConversations == ["here-a", "here-b", FX.farSession], "\(r.model.starredConversations)")
        // The app gives this Mac's list again, without the far star.
        r.model.setStarred(["here-b"])
        #expect(r.model.starredConversations == ["here-b", FX.farSession] && r.model.isStarred)
        let starred = try #require(r.model.pickerSections.first { section in section.rows.contains { $0.id == FX.farSession } })
        #expect(starred.title.hasPrefix("Starred"), "\(starred.title)")
        await r.model.toggleStar()
        sent = try #require(await writer.calls.last?.json)
        #expect(sent["op"] as? String == "unstar" && sent["machine"] as? String == FX.farUpMachine)
        #expect(!r.model.isStarred && r.model.starredConversations == ["here-b"])
    }

    /// Kept here, so taken off here, whether its machine answers or not.
    @Test(arguments: [FX.farSession, FX.farDownSession]) func aStarThisMacKeptForAFarConversationIsTakenOffHere(session: String) async throws {
        let writer = FixtureReaderWriter()
        let r = try await rig(session, writer: writer)
        r.model.setStarred([session])
        #expect(r.model.isStarred && r.model.starRefusal == nil)
        await r.model.toggleStar()
        let sent = try #require(await writer.calls.last?.json)
        #expect(sent["op"] as? String == "unstar" && sent["conv"] as? String == session && sent["machine"] == nil)
        #expect(!r.model.isStarred && r.model.starredConversations.isEmpty)
    }

    @Test func aStarsReadThatAStarChangeOvertookIsDropped() async throws {
        let r = try await rig()
        let slow = SlowStars()
        let read = Task { await r.model.readFarStars(slow) }
        try await until { slow.asked }
        await r.model.toggleStar()
        #expect(r.model.isStarred)
        // The answer on its way was asked before the change: it does not take the star off.
        slow.release()
        await read.value
        #expect(r.model.isStarred)
        // One asked after it is taken.
        let again = Task { await r.model.readFarStars(slow) }
        try await until { slow.asked }
        slow.release()
        await again.value
        #expect(!r.model.isStarred)
    }

    @Test func aStarOfThisMacsNamesNoMachine() async throws {
        let writer = FixtureReaderWriter()
        let r = try await rig(Self.localID, writer: writer)
        await r.model.toggleStar()
        await r.model.toggleStar()
        let bodies = await writer.calls.compactMap(\.json)
        #expect(bodies.map { $0["op"] as? String } == ["star", "unstar"] && bodies.allSatisfy { $0["machine"] == nil && $0["conv"] as? String == Self.localID })
    }

    @Test func aFarStarNeverStarsThisMacsConversation() async throws {
        let seeded = FixtureMarks(stars: [Star(conv: Self.localID, starred: 5, machine: FX.farUpMachine), Star(conv: FX.farIdleSession, starred: 4, machine: FX.farUpMachine),
                                          Star(conv: FX.farSession, starred: 3, machine: FX.farDownMachine)])
        let r = try await rig(Self.localID, seeded: seeded)
        try await until { !r.model.starredConversations.isEmpty }
        // Only the star that names a conversation its machine lists.
        #expect(r.model.starredConversations == [FX.farIdleSession] && !r.model.isStarred, "\(r.model.starredConversations)")
    }

    @Test func farStarsAreReadOnTheMarksBeatNewestFirst() async throws {
        let seeded = FixtureMarks(stars: [Star(conv: FX.farSession, starred: 3, machine: FX.farUpMachine), Star(conv: "here-a", starred: 8),
                                          Star(conv: FX.farIdleSession, starred: 7, machine: FX.farUpMachine)])
        let r = try await rig(seeded: seeded)
        r.model.setStarred(["here-b"])
        try await until { r.model.starredConversations.count == 3 }
        // This Mac's own stars come from the app, never from this read.
        #expect(r.model.starredConversations == ["here-b", FX.farIdleSession, FX.farSession] && r.model.isStarred)
    }

    @Test(arguments: [(FX.farDownSession, "lab-2 is not reachable since "), (FarMarksTests.oldID, "lab-3 needs an update before a star can change there.")])
    func aStarTheMachineCannotTakeSaysWhy(session: String, words: String) async throws {
        let writer = FixtureReaderWriter()
        let r = try await rig(session, writer: writer)
        // Pressable, as the page's: the help says why, and so does the press.
        #expect(r.model.canStar && r.model.starRefusal?.hasPrefix(words) == true)
        await r.model.toggleStar()
        #expect(r.model.navigation.notice?.hasPrefix(words) == true)
        #expect(await writer.calls.isEmpty)
    }

    // MARK: The requests on the wire

    @Test func theMachinesHeaderGoesOnTheListsAndTheFarObjectOnly() async throws {
        let server = try await FakeReaderServer.start(folder: try folder())
        defer { server.stop() }
        for route in ["pins", "stars", "hidden", "reply-queue"] { server.routes["/api/transcript-reader/" + route] = Data(#"{"status":"ok"}"#.utf8) }
        let source = HTTPReaderSource(base: server.base)
        let backend = LiveMarksBackend(reader: source, writer: HTTPReaderWriter(connection: source.connection))
        let index = try await source.index()
        _ = try await source.conversation(of: try #require(index.entry(forSession: FX.farSession)))
        _ = try await source.conversation(of: try #require(index.entry(forSession: Self.localID)))
        for kind in MarkKind.allCases {
            _ = try await backend.read(kind)
            _ = try await backend.write(kind, ["op": "x"])
        }
        _ = try await backend.stars()
        _ = try await HTTPReaderWriter(connection: source.connection).post("stars", json: ["op": "star"])
        func header(_ method: String, _ path: String) -> [String?] { server.seen.filter { $0.method == method && $0.path.hasSuffix(path) }.map(\.machines) }
        for route in ["/pins", "/hidden"] { #expect(header("GET", route) == ["1"] && header("POST", route) == ["1"], "\(route)") }
        #expect(header("GET", "/stars") == ["1"] && header("POST", "/stars") == ["1"])
        #expect(header("GET", "/reply-queue") == [nil] && header("POST", "/reply-queue") == [nil])
        #expect(header("GET", "m/\(FX.farUpMachine)/s/\(FX.farSession).json") == ["1"])
        // The list is asked as a caller that reads machines too: that is what lists another machine's answer sheets. A file of this Mac is not.
        #expect(header("GET", "s/\(Self.localID).json").filter { $0 != nil }.isEmpty && header("GET", "index.json") == ["1"])
    }

    @Test func aListReadWithAQueryIsStillThatList() {
        #expect(ReaderRoutePath.readsMachines("/api/transcript-reader/pins?x=1") && ReaderRoutePath.readsMachines("/api/transcript-reader/stars"))
        for other in ["/api/transcript-reader/reply-queue", "/api/transcript-reader/pinsx", "/api/transcript-reader/open-asks", "/pins", "/api/transcript-reader/folder-pins"] {
            #expect(!ReaderRoutePath.readsMachines(other), "\(other)")
        }
    }

    @Test func aStarReadThatNamesNoMachineIdIsLeftOut() {
        let data = Data(#"{"stars":[{"conv":"a","starred":1},{"conv":"b","starred":2,"machine":"UP"},{"conv":"c","starred":3,"machine":7},{"conv":"d","starred":4,"machine":"lab-1"}]}"#.utf8)
        #expect(MarksStore.stars(data) == [Star(conv: "d", starred: 4, machine: "lab-1"), Star(conv: "a", starred: 1)])
        #expect(MarksStore.stars(Data(#"{"status":"ok"}"#.utf8)) == nil)
    }
}
