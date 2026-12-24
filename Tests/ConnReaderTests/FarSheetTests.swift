import Testing
import Foundation
import SwiftUI
@testable import ConnReader

/// A far sender that says nothing until the test lets it: a send on its way while the app quits or the screen changes.
private actor Waiting: ReaderSending, FarReaderSending {
    private(set) var sent: [FarSend] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func send(_ message: FarSend) async -> FarReply {
        sent.append(message)
        await withCheckedContinuation { waiting.append($0) }
        return .noAnswer
    }
    func send(session: String, text: String, images: [String]) async -> SendOutcome { .notSent("Not used.") }
    func release() { waiting.forEach { $0.resume() }; waiting = [] }
}

/// A sender that can only type into this Mac's panes.
private actor LocalOnly: ReaderSending {
    private(set) var count = 0
    func send(session: String, text: String, images: [String]) async -> SendOutcome { count += 1; return .notSent("Not used.") }
}

/// The far replies a test gives, in order; the last one stays.
private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [FarReply]
    init(_ replies: [FarReply]) { left = replies }
    func next() -> FarReply { lock.withLock { left.count > 1 ? left.removeFirst() : left[0] } }
}

/// The answer sheet of a conversation on a linked machine (multi-machine slice X2, part D): where it is read from, where its answers go, and what a try
/// leaves behind. Made-up conversations in a temporary folder and stand-in senders: nothing reaches a real reader, machine or pane.
@Suite("Answer sheet: another machine's conversation", .serialized) @MainActor struct FarSheetTests {
    typealias FX = FakeReaderData
    nonisolated static let sid = FX.farSession
    nonisolated static let machine = FX.farUpMachine
    nonisolated static let localID = "00000000-0000-4000-8000-00000000fa0a"
    nonisolated static let otherID = "cccccccc-0000-4000-8000-00000000fa0c"
    nonisolated static let delivered = FarReply.answered(SentInfo(label: "far-review", agent: "working", delivery: .delivered), already: false, at: nil)

    nonisolated static func machines(_ status: MachineStatus.Status = .up, caps: [String] = ["send"]) -> [MachineStatus] {
        [MachineStatus(id: "here", isSelf: true),
         MachineStatus(id: machine, label: machine, status: status, since: status == .up ? nil : 1_797_000_000, caps: caps),
         MachineStatus(id: FX.farDownMachine, caps: ["send"])]
    }

    /// The far conversation with its answer sheet, as its machine lists it.
    nonisolated static func far(_ id: String = sid, machine: String? = machine, sheets: [[String: Any]]? = nil, status: String = "working", live: Bool = true,
                    ids: [String]? = nil) -> FX.Conversation {
        var fields: [String: Any] = ["pane": ["label": "far-review", "live": live, "status": status]]
        if let ids { fields["ids"] = ids }
        return FX.Conversation(id: id, pane: "far-review", exchanges: FX.farExchanges(id: id), answerSheets: sheets ?? [FX.farQuestionnaire(id: id)],
                               entryFields: fields, machine: machine)
    }

    func folder(_ convs: [FX.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-farsheet-\(UUID().uuidString)")
        try FX.write(convs, to: dir, machines: FX.fixtureMachines())
        return dir
    }

    /// Rewrites the list's `sheets` entry of one conversation, as a broken or hostile list would name it.
    func list(_ dir: URL, sheetOf id: String, at object: String) throws {
        let url = dir.appendingPathComponent("index.json")
        var index = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var sheets = try #require(index["sheets"] as? [String: Any])
        sheets[id] = ["object": object, "stamp": "abcdef0123456789"]
        index["sheets"] = sheets
        try JSONSerialization.data(withJSONObject: index).write(to: url)
    }

    @MainActor struct Rig {
        let model: AnswerSheetModel
        let host: SheetEnv.Host
        let bar: MessageBarModel
        let sender: FixtureSender
        let clock: ManualClock
        let storage: MemoryDraftStorage
        let folder: URL
        var entry: LiveIndex.Entry { host.entry! }
    }

    func rig(_ convs: [FX.Conversation] = [far()], replies: [FarReply] = [delivered], sender: ReaderSending? = nil, gate: SendGate = OpenSendGate(),
             storage: MemoryDraftStorage = MemoryDraftStorage(), start: Double = FX.farAskedAt + 60, open: String? = FX.farSheetID(),
             session: String = sid) async throws -> Rig {
        let dir = try folder(convs)
        let source = FolderReaderSource(folder: dir)
        let entry = try #require(try await source.index().entry(forSession: session))
        let clock = ManualClock(start: start)
        let fixture = FixtureSender(), script = Replies(replies)
        await fixture.answerFar { _ in script.next() }
        let bar = MessageBarModel(clock: clock, drafts: DraftStore(storage: storage, now: { clock.time }), sender: sender ?? fixture, gate: gate)
        bar.machines = Self.machines()
        bar.setConversation(entry)
        let host = SheetEnv.Host(source: source, bar: bar, entry: entry)
        let model = AnswerSheetModel(now: { clock.time })
        model.host = host
        if let open { model.open(open); await model.opened() }
        return Rig(model: model, host: host, bar: bar, sender: fixture, clock: clock, storage: storage, folder: dir)
    }

    func settle(_ model: AnswerSheetModel, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain({ !model.isSending }, sourceLocation: sourceLocation)
    }

    /// Nothing went to this Mac's route, whatever went far.
    func expectNothingLocal(_ r: Rig, sourceLocation: SourceLocation = #_sourceLocation) async {
        let local = await r.sender.calls
        #expect(local.isEmpty, "this Mac's route was asked: \(local)", sourceLocation: sourceLocation)
    }

    func far(_ r: Rig) async -> [FarSend] { await r.sender.farCalls }

    // MARK: Reading

    @Test func aFarSheetsPathIsAllowedAndNothingElseUnderAMachine() {
        for ok in ["m/lab-1/a/\(Self.sid).json", "m/lab-1/s/\(Self.sid).json", "a/\(Self.sid).json", "s/x.json"] { #expect(ObjectPath.valid(ok), "\(ok)") }
        for bad in ["m/lab-1/n/x.json", "m/lab-1/steps/x.json", "m/lab-1/a/x/y.json", "m/lab-1/a/../s/x.json", "m/Lab/a/x.json", "m//a/x.json",
                    "m/lab-1/a/x.json\n", "m/lab-1/a/x.html"] {
            #expect(!ObjectPath.valid(bad), "\(bad)")
        }
    }

    @Test func theListIsAskedAsACallerThatReadsMachinesAndAFarSheetIsReadFromItsMachine() async throws {
        let server = try await FakeReaderServer.start(folder: try folder([Self.far()]))
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        let index = try await source.index()
        let listed = try #require(index.sheets[Self.sid])
        #expect(listed.object == "m/\(Self.machine)/a/\(Self.sid).json")
        let sheets = try AnswerSheet.decodeAll(try await source.object(listed.object))
        #expect(sheets.map(\.title) == ["The new list"] && sheets.first?.typed?.sha == "1f2e3d4c")
        let asked = server.seen.filter { $0.path.hasSuffix("index.json") || $0.path.hasSuffix("/a/\(Self.sid).json") }
        #expect(asked.count == 2 && asked.allSatisfy { $0.machines == "1" }, "\(asked)")
    }

    @Test func aFarSheetIsNeverReadFromThisMacsFolder() async throws {
        let r = try await rig(open: nil)
        // A file of the same id under this Mac's `a/`: it must not be the one read.
        try FileManager.default.createDirectory(at: r.folder.appendingPathComponent("a"), withIntermediateDirectories: true)
        let decoy = SheetEnv.sheet(at: FX.farAskedAt, title: "DECOY", extra: ["session": Self.sid])
        try JSONSerialization.data(withJSONObject: ["questionnaires": [decoy]]).write(to: r.folder.appendingPathComponent("a/\(Self.sid).json"))
        r.model.open(FX.farSheetID()); await r.model.opened()
        #expect(r.model.current?.title == "The new list" && r.model.current?.machine == Self.machine)
    }

    @Test(arguments: ["a/\(Self.sid).json", "m/\(FX.farDownMachine)/a/\(Self.sid).json", "m/\(Self.machine)/a/\(Self.otherID).json",
                      "m/\(Self.machine)/s/\(Self.sid).json"])
    func aFarSheetListedInAnotherPlaceIsNotOpened(object: String) async throws {
        let r = try await rig(open: nil)
        try list(r.folder, sheetOf: Self.sid, at: object)
        r.model.open(FX.farSheetID()); await r.model.opened()
        #expect(r.model.phase == .missing("The list names this conversation's answer sheet in another place, so it is not opened.") && r.model.current == nil)
        r.model.send()
        #expect(await far(r).isEmpty)
        await expectNothingLocal(r)
    }

    @Test func aSheetOfThisMacIsNeverReadFromUnderAMachine() async throws {
        let local = FX.Conversation(id: Self.localID, pane: "here-review", exchanges: FX.farExchanges(id: Self.localID),
                                    answerSheets: [FX.farQuestionnaire(id: Self.localID)])
        let r = try await rig([local, Self.far()], open: nil, session: Self.localID)
        try list(r.folder, sheetOf: Self.localID, at: "m/\(Self.machine)/a/\(Self.sid).json")
        r.model.open(FX.farSheetID(Self.localID)); await r.model.opened()
        #expect(r.model.current == nil && r.model.phase == .missing("The list names this conversation's answer sheet in another place, so it is not opened."))
    }

    @Test func aMachineThatListsNoSheetSaysSo() async throws {
        let r = try await rig([Self.far(sheets: [])])
        #expect(r.model.phase == .missing("\(Self.machine) lists no answer sheet for this conversation. If its copy of the node is older than this one, copy it again."))
    }

    @Test func linksInAFarSheetsWordsAreWebAddressesOnly() {
        let words = "[a](file:///example/notes/plan.md) [b](/example/notes/plan.md) [c](conn-reader:file?p=/example/notes/plan.md) "
            + "![d](/example/notes/shot.png) [e](notes/plan.md) /example/notes/plan.md `/example/notes/plan.md` <https://example.com/page>"
        let inline = SheetText.attributed(AskBox.inline(words)).runs.compactMap(\.link)
        let blocks = Markdown.blocks(words).flatMap { block -> [URL] in if case .paragraph(let i) = block { return i.compactMap(\.link) }; return [] }
        #expect(inline.map(\.absoluteString) == ["https://example.com/page"] && blocks.map(\.absoluteString) == ["https://example.com/page"], "\(inline) \(blocks)")
    }

    // MARK: Where the answers go

    @Test func theAnswersGoToTheListedConversationOnItsMachine() async throws {
        // A sheet file that names another conversation: the list says where the answers go, never the file.
        var forged = FX.farQuestionnaire()
        forged["session"] = Self.otherID
        let r = try await rig([Self.far(sheets: [forged])])
        #expect(r.model.current?.session == Self.sid && r.model.current?.machine == Self.machine)
        #expect(r.model.meta.hasPrefix("\(Self.machine) \u{00B7} far-review \u{00B7} asked "), "\(r.model.meta)")
        r.model.pick("A1", "yes")
        #expect(r.model.why?.text == "Send goes straight to far-review in Herdr on \(Self.machine).", "\(r.model.why?.text ?? "none")")
        let line = r.model.message
        #expect(line.hasSuffix("A1=yes") && r.model.pointer + r.model.answers == line)
        r.model.send()
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 1 && sends.first?.machine == Self.machine && sends.first?.session == Self.sid && sends.first?.text == line && sends.first?.images == [])
        #expect(sends.first?.sendID.count == 36, "\(sends.first?.sendID ?? "none")")
        await expectNothingLocal(r)
        #expect(r.model.why?.text.hasPrefix("Sent to far-review on \(Self.machine) at ") == true, "\(r.model.why?.text ?? "none")")
        #expect(!r.model.canSend && r.model.sendLabel == "Sent", "the same answers are not sent twice")
        #expect(r.bar.hold.send(in: [Self.sid]) == nil)
    }

    @Test func theScreenIsCheckedAgainAtThePress() async throws {
        let r = try await rig()
        r.model.pick("A1", "yes")
        #expect(r.model.canSend)
        let opened = r.entry
        // Another conversation, the same id on another machine, and this Mac's conversation of that id.
        let others: [LiveIndex.Entry?] = [
            LiveIndex.Entry(id: Self.otherID, ids: [Self.otherID], object: "m/\(Self.machine)/s/\(Self.otherID).json", stamp: "1", pane: "far-review", paneLive: true,
                            machine: Self.machine, paneStatus: "working"),
            LiveIndex.Entry(id: Self.sid, ids: [Self.sid], object: "m/\(FX.farDownMachine)/s/\(Self.sid).json", stamp: "1", pane: "far-review", paneLive: true,
                            machine: FX.farDownMachine, paneStatus: "working"),
            LiveIndex.Entry(id: Self.sid, ids: [Self.sid], object: "s/\(Self.sid).json", stamp: "1", pane: "far-review"),
            nil,
        ]
        for other in others {
            r.host.entry = other
            #expect(r.model.sendReason == AnswerSheetModel.moved && !r.model.canSend, "\(other?.object ?? "none")")
            r.model.send()
        }
        r.host.entry = opened
        #expect(r.model.canSend)
        #expect(await far(r).isEmpty)
        await expectNothingLocal(r)
    }

    @Test func aListThatNamesTheSheetNoLongerTurnsSendOffBeforeItIsReadAgain() async throws {
        let r = try await rig()
        r.model.pick("A1", "yes")
        #expect(r.model.canSend)
        let index = try await r.host.source.index()
        let elsewhere = ["a/\(Self.sid).json", "m/\(FX.farDownMachine)/a/\(Self.sid).json"]
        let lists = elsewhere.map { [Self.sid: LiveIndex.SheetEntry(object: $0, stamp: "abcdef01")] } + [[:]]
        for sheets in lists {
            // Nothing is awaited between the new list and the press, so the old sheet is still the one on screen.
            r.model.noteIndex(LiveIndex(asOf: index.asOf, conversations: index.conversations, machines: index.machines, sheets: sheets))
            #expect(r.model.current != nil && !r.model.canSend
                    && r.model.sendReason == "\(Self.machine) lists no answer sheet for this conversation now, so Send is off. Copy still works.",
                    "\(r.model.sendReason ?? "on")")
            r.model.send()
        }
        #expect(await far(r).isEmpty)
        await expectNothingLocal(r)
    }

    @Test func aSheetOfThisMacIsNotSentWhileAFarConversationShows() async throws {
        let local = FX.Conversation(id: Self.localID, pane: "here-review", exchanges: FX.farExchanges(id: Self.localID),
                                    answerSheets: [FX.farQuestionnaire(id: Self.localID)])
        let r = try await rig([local, Self.far()], open: FX.farSheetID(Self.localID), session: Self.localID)
        r.model.pick("A1", "yes")
        #expect(r.model.current?.machine == nil && r.model.canSend, "\(r.model.sendReason ?? "")")
        let here = r.entry
        r.host.entry = try await r.host.source.index().entry(forSession: Self.sid)
        #expect(r.host.entry?.machine == Self.machine && r.model.sendReason == AnswerSheetModel.moved && !r.model.canSend)
        r.model.send()
        try await settle(r.model)
        await expectNothingLocal(r)
        #expect(await far(r).isEmpty)
        r.host.entry = here
        #expect(r.model.canSend)
    }

    @Test func whereItGoesIsFixedWhenSendIsPressed() async throws {
        let r = try await rig()
        r.model.pick("A1", "yes")
        let line = r.model.message
        r.model.send()
        // The screen changes and the sheet closes before the request has started.
        r.host.entry = LiveIndex.Entry(id: Self.otherID, ids: [Self.otherID], object: "s/\(Self.otherID).json", stamp: "1", pane: "Atlas")
        r.model.noteEntry(r.host.entry)
        #expect(!r.model.isOpen)
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 1 && sends.first?.machine == Self.machine && sends.first?.session == Self.sid && sends.first?.text == line)
        await expectNothingLocal(r)
    }

    /// The reader's own model: the sheet of a far conversation closes when the conversation on screen moves.
    func reader(_ dir: URL) async throws -> (ReaderModel, FixtureSender) {
        let sender = FixtureSender()
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.writer = FixtureReaderWriter()
        m.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sender)
        m.bar?.onTurnOn = {}
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: Self.sid)
        try await waitOnMain({ m.phase == .ready && m.whole && m.session == Self.sid }, sourceLocation: #_sourceLocation)
        m.controller.settle()
        return (m, sender)
    }

    @Test func aFarReplyOpensItsSheetFromItsButtonAndTheHeader() async throws {
        let (m, _) = try await reader(try folder([Self.far()]))
        let asking = FX.uid(Self.sid, 1)
        #expect(m.hasAnswerSheet)
        #expect(m.controller.linkCount(prefix: "conn-reader:turn?a=sheet", inTurn: asking) == 1)
        #expect(m.controller.linkCount(prefix: "conn-reader:turn?a=\(SheetFix.action)", inTurn: asking) == 0, "no Sheet mark and no Re-render")
        let turn = try #require(m.turn(asking))
        #expect(turn.typedAsk && turn.sheetCards.map(\.key) == ["A1", "A2"] && turn.sheetCount == 2)
        let text = m.controller.storage.string
        #expect(text.contains("Typed ask") && text.contains("Keep the old list as a copy?"), "the ask box lists the cards")
        let link = "conn-reader:turn?a=sheet&v=\(FX.farSheetID())"
        let at = try #require(m.controller.offset(ofLink: link, inTurn: asking))
        #expect(m.controller.activate(link: link, atOffset: at))
        await m.answerSheet.opened()
        #expect(m.answerSheet.current?.title == "The new list" && m.answerSheet.current?.machine == Self.machine)
        m.answerSheet.close()
        m.openNewestAnswerSheet()
        await m.answerSheet.opened()
        #expect(m.answerSheet.phase == .ready && m.answerSheet.current?.session == Self.sid)
    }

    @Test(arguments: ["machine", "clear", "local"]) func aFarSheetClosesWhenItsConversationMoves(how: String) async throws {
        let dir = try folder([Self.far()])
        let (m, sender) = try await reader(dir)
        m.openNewestAnswerSheet()
        await m.answerSheet.opened()
        m.answerSheet.pick("A1", "yes")
        #expect(m.answerSheet.canSend)
        switch how {
        case "machine": try FX.write([Self.far(machine: FX.farDownMachine)], to: dir, machines: FX.fixtureMachines())
        case "clear": try FX.write([Self.far(Self.otherID, ids: [Self.otherID, Self.sid])], to: dir, machines: FX.fixtureMachines())
        default: try FX.write([Self.far(machine: nil)], to: dir, machines: FX.fixtureMachines())
        }
        await m.pollOnce()
        try await waitOnMain({ !m.answerSheet.isOpen }, sourceLocation: #_sourceLocation)
        m.answerSheet.send()
        let sends = await sender.farCalls, local = await sender.calls
        #expect(sends.isEmpty && local.isEmpty)
    }

    // MARK: When Send is off

    @Test func aFarSheetIsSentOnlyWhenItsMachineAndPaneCanTakeIt() async throws {
        let r = try await rig()
        r.model.pick("A1", "yes")
        func off(_ why: String, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(r.model.sendReason?.contains(why) == true && !r.model.canSend, "\(r.model.sendReason ?? "on")", sourceLocation: sourceLocation)
            r.model.send()
        }
        r.bar.machines = Self.machines(.down)
        off("is not reachable since ")
        r.bar.machines = Self.machines(.needsUpdate)
        off("needs an update before it can take a Send")
        r.bar.machines = Self.machines(caps: [])
        off("cannot take a Send yet")
        r.bar.machines = [MachineStatus(id: "here", isSelf: true)]
        off("which this reader does not list")
        r.bar.machines = Self.machines()
        func pane(_ pane: String?, live: Bool = true, status: String?) -> LiveIndex.Entry {
            LiveIndex.Entry(id: Self.sid, ids: [Self.sid], object: "m/\(Self.machine)/s/\(Self.sid).json", stamp: "1", pane: pane, paneLive: live, machine: Self.machine,
                            paneStatus: status)
        }
        r.host.entry = pane(nil, status: "working")
        off("No live Herdr pane of \(Self.machine)")
        r.host.entry = pane("far-review", live: false, status: "working")
        off("No live Herdr pane of \(Self.machine)")
        r.host.entry = pane("far-review", status: "blocked")
        off("is at a permission prompt or question")
        r.host.entry = pane("far-review", status: nil)
        off("cannot tell what far-review is doing")
        #expect(await far(r).isEmpty)
        await expectNothingLocal(r)
    }

    @Test func thisMacsGateSaysNothingAboutAFarPane() async throws {
        let r = try await rig(gate: SheetEnv.Blocked())
        r.model.pick("A1", "yes")
        #expect(r.model.sendReason == nil && r.model.canSend, "\(r.model.sendReason ?? "")")
    }

    @Test func aSenderThatCannotSendFarSendsNothing() async throws {
        let local = LocalOnly()
        let r = try await rig(sender: local)
        r.model.pick("A1", "yes")
        #expect(r.model.sendReason == "This reader has no way to send to another machine, so Send is off. Copy still works.")
        r.model.send()
        try await settle(r.model)
        #expect(await local.count == 0, "it never falls back to this Mac's route")
        r.bar.sender = nil
        #expect(r.model.sendReason == WritesWords.controlOff)
    }

    // MARK: Never typed twice

    @Test func aTryWithNoAnswerGoesAgainUnderTheSameId() async throws {
        let r = try await rig(replies: [.noAnswer, Self.delivered])
        r.model.pick("A1", "yes")
        r.model.send()
        try await settle(r.model)
        #expect(r.model.why?.text == "Not confirmed: the reader did not answer. It may have been sent." && r.model.why?.bad == true, "\(r.model.why?.text ?? "none")")
        #expect(r.model.canSend)
        // Closed and opened again, the sheet still says it.
        r.model.close()
        r.model.open(FX.farSheetID()); await r.model.opened()
        #expect(r.model.why?.text == AnswerSheetModel.earlierTry, "\(r.model.why?.text ?? "none")")
        r.model.send()
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 2 && sends[0].sendID == sends[1].sendID && sends[0].text == sends[1].text)
        #expect(!r.model.canSend)
    }

    @Test func pastMidnightTheSameAnswersKeepTheirId() async throws {
        let r = try await rig(replies: [.noAnswer, Self.delivered])
        r.model.pick("A1", "yes")
        let first = r.model.message
        r.model.send()
        try await settle(r.model)
        // Three days on, the pointer is worded with its date: the kept try's words go again, and the line shown is the line sent.
        r.clock.advance(3 * 86_400)
        r.model.close()
        r.model.open(FX.farSheetID()); await r.model.opened()
        let q = try #require(r.model.current)
        #expect(SheetRules.pointer(q, now: Date(timeIntervalSince1970: r.clock.time)) != SheetRules.pointer(q, now: Date(timeIntervalSince1970: q.at)))
        #expect(r.model.message == first && r.model.pointer + r.model.answers == first)
        r.model.send()
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 2 && sends[0].sendID == sends[1].sendID && sends[1].text == first)
        // It landed: the kept try is gone and the line reads as today's, and these answers still do not go again.
        #expect(r.model.message != first && !r.model.canSend && r.model.sendLabel == "Sent", "\(r.model.sendLabel)")
        r.model.send()
        #expect(await far(r).count == 2)
    }

    @Test func aCompactionThereBetweenTwoTriesKeepsTheId() async throws {
        let r = try await rig(replies: [.noAnswer, Self.delivered])
        r.model.pick("A1", "yes")
        let first = r.model.message
        r.model.send()
        try await settle(r.model)
        // That machine compacts the session and writes the sheet again: the line's opening reads another way now.
        var compacted = FX.farQuestionnaire()
        compacted["compacted_away"] = true
        compacted["log"] = "/example/logs/far.jsonl"
        try FX.write([Self.far(sheets: [compacted])], to: r.folder, machines: FX.fixtureMachines())
        r.model.close()
        r.model.noteIndex(try await r.host.source.index())
        r.model.open(FX.farSheetID()); await r.model.opened()
        let q = try #require(r.model.current)
        let opening = SheetRules.pointer(q, now: Date(timeIntervalSince1970: r.clock.time))
        #expect(q.compactedAway && !first.hasPrefix(opening), "\(opening)")
        #expect(r.model.why?.text == AnswerSheetModel.earlierTry, "\(r.model.why?.text ?? "none")")
        #expect(r.model.message == first && r.model.pointer + r.model.answers == first)
        r.model.send()
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 2 && sends[0].sendID == sends[1].sendID && sends[1].text == first)
    }

    @Test(arguments: [FarReply.refused(status: 503, code: "peer_down", message: "lab-1 is not reachable, so nothing was sent."),
                      FarReply.notSent("Not sent: writes are off.")], ["compacted", "a later day"])
    func afterATryThatTypedNothingTheCurrentLineGoesUnderANewId(refusal: FarReply, change: String) async throws {
        let r = try await rig(replies: [refusal, .noAnswer])
        r.model.pick("A1", "yes")
        let first = r.model.message
        r.model.send()
        try await settle(r.model)
        if change == "compacted" {
            var compacted = FX.farQuestionnaire()
            compacted["compacted_away"] = true
            compacted["log"] = "/example/logs/far.jsonl"
            try FX.write([Self.far(sheets: [compacted])], to: r.folder, machines: FX.fixtureMachines())
        } else {
            r.clock.advance(3 * 86_400)
        }
        r.model.close()
        r.model.noteIndex(try await r.host.source.index())
        r.model.open(FX.farSheetID()); await r.model.opened()
        let q = try #require(r.model.current)
        let current = SheetRules.pointer(q, now: Date(timeIntervalSince1970: r.clock.time)) + r.model.answers
        #expect(current != first && r.model.message == current && r.model.pointer + r.model.answers == current, "\(r.model.message)")
        r.model.copy()
        #expect(r.host.copied == [current])
        r.model.send()
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 2 && sends[0].sendID != sends[1].sendID && sends.last?.text == current)
        // The new try got no answer: it is the one these words are kept under, for the message box too.
        let kept = r.bar.hold.keptSends(in: r.bar.drafts.storage).find(session: Self.sid, machine: Self.machine, text: current, photos: [])
        #expect(kept?.sendID == sends.last?.sendID)
    }

    /// The same line twice on one day: the try that typed nothing does not stand in front of the one in doubt.
    @Test func aRefusedTrysIdIsNotFoundByItsWordsOnceTheyAreTriedAgain() async throws {
        let r = try await rig(replies: [.notSent("Not sent: writes are off."), .noAnswer])
        r.model.pick("A1", "yes")
        let line = r.model.message
        for _ in 0..<2 {
            r.model.send()
            try await settle(r.model)
        }
        let sends = await far(r)
        let kept = r.bar.hold.keptSends(in: r.bar.drafts.storage).find(session: Self.sid, machine: Self.machine, text: line, photos: [])
        #expect(sends.count == 2 && sends[0].sendID != sends[1].sendID && kept?.sendID == sends.last?.sendID)
    }

    /// A reply asked at the same minute a day before, in the same words: each on its own day, the two lines read alike, and they are still two sheets.
    @Test func twoSheetsWhoseLinesReadAlikeNeverShareAnId() async throws {
        let day = 86_400.0
        var older = FX.farQuestionnaire()
        older["at"] = FX.farAskedAt - day
        older["title"] = "Older"
        let olderID = "\(Self.sid.prefix(8)):\(Int(FX.farAskedAt - day))"
        let r = try await rig([Self.far(sheets: [older, FX.farQuestionnaire()])], replies: [.noAnswer, Self.delivered], start: FX.farAskedAt - day + 60,
                              open: olderID)
        r.model.pick("A1", "yes")
        let first = r.model.message
        r.model.send()
        try await settle(r.model)
        r.clock.advance(day)
        r.model.close()
        r.model.open(FX.farSheetID()); await r.model.opened()
        r.model.pick("A1", "yes")
        #expect(r.model.current?.title == "The new list" && r.model.message == first, "\(r.model.message)")
        #expect(r.model.why?.text != AnswerSheetModel.earlierTry, "\(r.model.why?.text ?? "none")")
        r.model.send()
        try await settle(r.model)
        let sends = await far(r)
        #expect(sends.count == 2 && sends[0].sendID != sends[1].sendID)
    }

    @Test(arguments: [
        (FarReply.refused(status: 409, code: "maybe_sent", message: "A message with this id was being typed, so nothing was typed again."), false),
        (FarReply.refused(status: 409, code: "send_id_reused", message: "That send id was used for another message."), false),
        (FarReply.answered(SentInfo(label: "far-review", agent: "idle", delivery: .notDelivered), already: false, at: nil), true),
        (FarReply.refused(status: 503, code: "peer_down", message: "lab-1 is not reachable, so nothing was sent."), true),
        (FarReply.refused(status: 504, code: "peer_unconfirmed", message: "No answer."), true),
        (FarReply.notSent("Not sent: writes are off."), true),
    ])
    func whatTheFarNodeSaysDecidesWhetherTheAnswersGoAgain(reply: FarReply, again: Bool) async throws {
        let r = try await rig(replies: [reply])
        r.model.pick("A1", "yes")
        r.model.send()
        try await settle(r.model)
        let words = try #require(r.model.why?.text)
        #expect(r.model.why?.bad == true && !words.isEmpty && !words.contains("box"), "\(words)")
        #expect(r.model.canSend == again, "\(r.model.sendLabel): \(words)")
        if !again {
            #expect(r.model.sendLabel == "May have gone")
            r.model.pick("A1", "no")
            #expect(r.model.canSend, "a changed answer is a new send")
        }
        await expectNothingLocal(r)
    }

    @Test func aCutLinkTypesTheAnswersOnce() async throws {
        let sid = FakeFarNode.session
        let dir = try folder([Self.far(sid)])
        let server = try await FakeReaderServer.start(folder: dir)
        defer { server.stop() }
        let connection = ReaderConnection(base: server.base)
        let source = HTTPReaderSource(connection: connection)
        let entry = try #require(try await source.index().entry(forSession: sid))
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: HTTPReaderSender(writer: HTTPReaderWriter(connection: connection)))
        bar.machines = Self.machines()
        bar.setConversation(entry)
        let host = SheetEnv.Host(source: source, bar: bar, entry: entry)
        let model = AnswerSheetModel(); model.host = host
        model.open(FX.farSheetID(sid)); await model.opened()
        model.pick("A1", "yes")
        let line = model.message
        server.farFates([.cutAfterTyping])
        model.send()
        try await settle(model)
        #expect(model.canSend, "\(model.why?.text ?? "none")")
        model.send()
        try await settle(model)
        #expect(server.farTyped == [FakeFarNode.Typed(machine: Self.machine, session: sid, text: line, images: [])])
        #expect(server.posts.count == 2 && server.posts.allSatisfy { $0.path == "/api/transcript-reader/send" })
    }

    // MARK: What a try leaves behind

    @Test func afterARestartTheBarDoesNotTakeTheSheetsWords() async throws {
        let storage = MemoryDraftStorage()
        let r = try await rig(replies: [.noAnswer], storage: storage)
        r.model.pick("A1", "yes")
        r.model.send()
        try await settle(r.model)
        let (next, _) = BarFixtures.bar(clock: r.clock, storage: storage, entry: r.entry)
        #expect(next.text.isEmpty && next.resultText == nil && !next.canRetry, "\(next.text) \(next.resultText ?? "")")
    }

    @Test func anAppThatQuitsWithATryOutShowsItInTheBarUnderTheSameId() async throws {
        let storage = MemoryDraftStorage()
        let waiting = Waiting()
        let r = try await rig(sender: waiting, storage: storage)
        r.model.pick("A1", "yes")
        let line = r.model.message
        r.model.send()
        var sent: [FarSend] = []
        for _ in 0..<500 where sent.isEmpty { sent = await waiting.sent; try await Task.sleep(nanoseconds: 2_000_000) }
        let first = try #require(sent.first)
        #expect(r.model.isSending && r.model.why?.bad != true && r.model.why?.text != AnswerSheetModel.earlierTry, "a first try on its way is no earlier try: \(r.model.why?.text ?? "none")")
        // The app that starts next finds the try, for the same machine and conversation.
        let (next, _) = BarFixtures.bar(clock: r.clock, storage: storage, entry: r.entry)
        #expect(next.text == line && next.canRetry && next.retryOffer?.sendID == first.sendID, "\(next.text)")
        #expect(next.retryOffer?.machine == Self.machine && next.retryOffer?.session == Self.sid)
        await waiting.release()
        try await settle(r.model)
    }

    @Test func picksOfOneSessionOnTwoMachinesStayApart() async throws {
        let r = try await rig()
        r.model.pick("A1", "yes")
        #expect(r.model.current?.storeKey == "tr-q:m/\(Self.machine):\(Self.sid):\(Int(FX.farAskedAt))")
        r.model.close()
        try FX.write([Self.far(machine: FX.farDownMachine)], to: r.folder, machines: FX.fixtureMachines())
        r.host.entry = try await r.host.source.index().entry(forSession: Self.sid)
        r.model.noteIndex(try await r.host.source.index())
        r.model.open(FX.farSheetID()); await r.model.opened()
        #expect(r.model.current?.machine == FX.farDownMachine && r.model.picks.isEmpty, "\(r.model.picks)")
    }

    @Test func aResultIsSaidUnderItsOwnSheetOnly() async throws {
        var older = FX.farQuestionnaire()
        older["at"] = FX.farAskedAt - 3600
        older["title"] = "Older"
        let r = try await rig([Self.far(sheets: [older, FX.farQuestionnaire()])])
        r.model.pick("A1", "yes")
        r.model.send()
        r.model.select("\(Self.sid.prefix(8)):\(Int(FX.farAskedAt - 3600))")
        try await settle(r.model)
        #expect(r.model.current?.title == "Older" && r.model.why?.text.hasPrefix("Sent to ") != true, "\(r.model.why?.text ?? "none")")
    }

    @Test func aKeptCopyOfAFarSheetSaysSo() async throws {
        let server = try await FakeReaderServer.start(folder: try folder([Self.far()]))
        defer { server.stop() }
        server.keptFar = true
        let source = HTTPReaderSource(base: server.base)
        let entry = try #require(try await source.index().entry(forSession: Self.sid))
        let host = SheetEnv.Host(source: source, bar: nil, entry: entry)
        let model = AnswerSheetModel(); model.host = host
        model.open(FX.farSheetID()); await model.opened()
        #expect(model.isKeptCopy && model.meta.hasSuffix("\u{00B7} a kept copy"), "\(model.meta)")
        // The machine answers again: the copy is read once more, though the list's stamp did not change.
        server.keptFar = false
        model.noteIndex(try await source.index())
        try await waitOnMain({ !model.isKeptCopy }, sourceLocation: #_sourceLocation)
    }
}
