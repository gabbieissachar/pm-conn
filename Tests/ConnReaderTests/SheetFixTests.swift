import Testing
import Foundation
@testable import ConnReader

// Slice Q9 task 1: the reply's Sheet button and its panel. The page's rules are `sheetFixOffered`, `paintSheetFix`, `markSheet` and `rerenderSheet` in
// `prototype/template.html`; the words expected below are the page's own.

private func turn(_ reply: String, uid: String = "u1234567", _ fields: [String: Any] = [:]) -> Turn {
    var o: [String: Any] = ["uid": uid, "label": "You", "input": "hi", "reply": reply, "reply_at": 1_796_000_100.0]
    for (k, v) in fields { o[k] = v }
    return try! LiveConversation.decode(try! JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
}

private let sheetLink = "conn-reader:turn?a=flag-sheet"

@Suite("Native reader Sheet button: which reply has it") struct SheetFixRuleTests {
    @Test func aReplyWithASheetOrAnOpenQuestionOrKeyedWordsHasIt() {
        #expect(SheetFix.offered(turn("Done.", ["sheet": "abcd1234:1796000100"])))
        #expect(SheetFix.offered(turn("Which one?", ["verdict": "needs-you"])))
        #expect(SheetFix.offered(turn("Answer as E1=a, E2=b.")))
        #expect(SheetFix.offered(turn("Please reply with the number.")))
    }

    @Test func anyOtherReplyDoesNot() {
        #expect(!SheetFix.offered(turn("The tests pass.", ["verdict": "no-action"])))
        #expect(!SheetFix.offered(turn("", ["verdict": "needs-you"])), "there is no reply to mark")
        #expect(!SheetFix.offered(turn("Which one?", uid: "u1", ["verdict": "needs-you"])), "the reader's store refuses an id this short")
    }

    @Test func theHeaderCarriesTheButtonAfterReplyAndPressesItOnceMarked() {
        let t = turn("Which one?", ["verdict": "needs-you"])
        let made = TurnTextMaker.make(t, buttons: TurnButtons.all)
        let reply = made.links.firstIndex { $0.hasPrefix("conn-reader:turn?a=reply") }
        let sheet = made.links.firstIndex(of: sheetLink + "&v=none")
        #expect(sheet != nil && reply != nil && reply! < sheet!)
        let marked = TurnTextMaker.make(t, open: [SheetFix.flaggedKey], buttons: TurnButtons.all)
        #expect(marked.styles.contains { $0.pill == PillKind.pressed.rawValue })
        #expect(!made.styles.contains { $0.pill == PillKind.pressed.rawValue })
    }

    /// The asks box checks count "Answer sheet" links by this prefix: the pill's link must not be one of them.
    @Test func thePillIsNotCountedAsAnAnswerSheetLink() {
        let made = TurnTextMaker.make(turn("Which one?", ["verdict": "needs-you"]))
        #expect(made.links.contains(sheetLink + "&v=none"))
        #expect(!made.links.contains { $0.hasPrefix("conn-reader:turn?a=sheet") })
    }

    @Test func anotherMachinesConversationAndAReaderWithoutTheMarksHaveNoButton() {
        #expect(ReaderModel.turnButtons(withMarks: true).contains { $0.name == SheetFix.action })
        #expect(!ReaderModel.turnButtons(withMarks: true, far: true).contains { $0.name == SheetFix.action })
        #expect(!ReaderModel.turnButtons(withMarks: false).contains { $0.name == SheetFix.action })
        #expect(ReaderModel.turnButtons(withMarks: true, far: true).contains { $0.name == "reply" }, "only Sheet goes")
    }
}

/// Records how long each route was asked to wait.
private actor WaitingWriter: ReaderWriter {
    private(set) var waits: [String: TimeInterval] = [:]
    func post(_ route: String, json: [String: Any], maxBytes: Int, timeout: TimeInterval?) async throws -> ReaderReply {
        waits[route] = timeout ?? 0
        return ReaderReply(status: 200, body: Data(#"{"status":"ok"}"#.utf8))
    }
}

/// A reader that keeps a change and then gives no answer.
private actor SilentFlags: SheetFlagsBackend {
    private let kept = FixtureSheetFlags(now: { 1_796_000_500 })
    func read() async throws -> Data { try await kept.read() }
    func change(_ body: [String: Any]) async throws -> Data {
        _ = try await kept.change(body)
        throw ReaderWriteError.mayHaveRun("timed out")
    }
    func rerender() async throws {}
}

/// The reader on a made-up conversation in a temporary folder, the stand-in as the marks of the Sheet button.
@MainActor @Suite("Native reader Sheet button: the panel", .serialized) struct SheetFixPanelTests {
    static let conv = "sheetcv1"
    static let other = "sheetcv2"
    var uid: String { FakeReaderData.uid(Self.conv, 0) }

    func conversation(_ fields: [String: Any] = [:]) -> FakeReaderData.Conversation {
        var e = FakeReaderData.exchange(Self.conv, 0, at: 1_796_000_000, reply: "Which of the two shall I ship?", input: "Plan it", steps: 0)
        e["verdict"] = "needs-you"
        for (k, v) in fields { e[k] = v }
        return FakeReaderData.Conversation(id: Self.conv, pane: "Sheets", exchanges: [e])
    }

    /// Another conversation, to switch to.
    func second() -> FakeReaderData.Conversation {
        FakeReaderData.Conversation(id: Self.other, pane: "Other", exchanges: [FakeReaderData.exchange(Self.other, 0, at: 1_796_000_000, reply: "Nothing to decide.", input: "Status?", steps: 0)])
    }

    func rig(seeded: Bool = false, documents: Bool = false) async throws -> (model: ReaderModel, fixture: FixtureSheetFlags, folder: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sheet-fix-\(UUID().uuidString)")
        try FakeReaderData.write([conversation(), second()], to: dir)
        let files = FolderReaderSource(folder: dir)
        let source: any ReaderSource = documents ? FixtureDocumentSource(files) : files
        let m = ReaderModel(source: source, cacheDir: nil)
        let fixture = FixtureSheetFlags(now: { 1_796_000_500 })
        if seeded { _ = try await fixture.change(["op": "flag", "key": uid + ":reply", "conv": Self.conv, "at": 1_796_000_060.0, "kind": "missing"]) }
        m.marks.backend = FixtureMarks()
        m.sheetFix.backend = fixture
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: Self.conv)
        try await waitOnMain({ m.phase == .ready && m.whole }, sourceLocation: #_sourceLocation)
        return (m, fixture, dir)
    }

    /// Clicks the reply's Sheet as a person does: the link in the turn's header.
    func click(_ m: ReaderModel, _ v: String = "none") throws {
        let link = sheetLink + "&v=" + v
        let at = try #require(m.controller.offset(ofLink: link, inTurn: uid))
        m.controller.activate(link: link, atOffset: at)
    }

    @Test func aClickOpensThePanelMarkPostsTheReplyAndClearTakesItOff() async throws {
        let r = try await rig()
        #expect(r.model.sheetFix.panel == nil)
        try click(r.model)
        let open = try #require(r.model.sheetFix.panel)
        #expect(open.line == "Not marked. It has no answer sheet.")
        #expect(open.markLabel == "Mark: this should be a sheet" && !open.marked && open.writable)

        await r.model.sheetFix.setMarked(true)
        let sent = await r.fixture.changes
        #expect(sent == [#"{"at":1796000060,"conv":"sheetcv1","key":"tsheetcv1-0:reply","kind":"missing","op":"flag"}"#])
        #expect(r.model.sheetFix.panel?.marked == true)
        #expect(r.model.sheetFix.panel?.line.hasPrefix("Marked as a reply that should have a sheet, ") == true)
        #expect(r.model.openKeys(of: uid).contains("flagged:reply"), "the button draws pressed")

        await r.model.sheetFix.setMarked(false)
        let after = await r.fixture.changes
        #expect(after.last == #"{"key":"tsheetcv1-0:reply","op":"unflag"}"#)
        #expect(r.model.sheetFix.panel?.marked == false)
        #expect(!r.model.openKeys(of: uid).contains("flagged:reply"))

        try click(r.model)
        #expect(r.model.sheetFix.panel == nil, "the same button closes it")
    }

    @Test func aMarksListTakesThePanelsPlaceAndTheOtherWayRound() async throws {
        let r = try await rig()
        try click(r.model)
        r.model.marks.togglePanel(.pins)
        #expect(r.model.sheetFix.panel == nil && r.model.marks.panel == .pins)
        try click(r.model)
        #expect(r.model.sheetFix.panel != nil && r.model.marks.panel == nil)
    }

    @Test func theDocumentsViewAndTheConversationTabTakeThePanelsPlace() async throws {
        let r = try await rig(documents: true)
        try click(r.model)
        r.model.openDocuments()
        #expect(r.model.documentsOpen && r.model.sheetFix.panel == nil, "the panel is not left over the Documents view")
        r.model.open(tab: .conversation)
        try click(r.model)
        #expect(r.model.sheetFix.panel != nil)
        r.model.open(tab: .conversation)
        #expect(r.model.sheetFix.panel == nil)
    }

    @Test func aMarkThatGotNoAnswerIsReadAgain() async throws {
        let r = try await rig()
        try click(r.model)
        // The list is read when the conversation opens and again by this click. Both go to the first stand-in: one still waiting would run after the change below
        // and bring the mark back by itself, with or without the read the mark asks for.
        try await waitOnMain({ await r.fixture.reads >= 2 }, sourceLocation: #_sourceLocation)
        r.model.sheetFix.backend = SilentFlags()
        await r.model.sheetFix.setMarked(true)
        #expect(r.model.sheetFix.panel?.status?.bad == true)
        #expect(r.model.sheetFix.panel?.marked == true, "the reader kept it, and the list that was read again says so")
    }

    /// The reader gives a build 3 minutes and first waits for one already running: the client must not give up before that.
    @Test func reRenderWaitsLongerThanTheReaderCanTake() async throws {
        let writer = WaitingWriter()
        try await LiveSheetFlagsBackend(reader: nil, writer: writer).rerender()
        let waits = await writer.waits
        #expect((waits["rerender"] ?? 0) > 2 * 180)
    }

    @Test func aReaderWithoutTheMarksReadsNoMarkedReplies() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sheet-fix-\(UUID().uuidString)")
        try FakeReaderData.write([conversation()], to: dir)
        let column = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil, withMarks: false)
        let fixture = FixtureSheetFlags()
        column.sheetFix.backend = fixture
        column.show(session: Self.conv)
        try await waitOnMain({ column.phase == .ready && column.whole }, sourceLocation: #_sourceLocation)
        await column.sheetFix.refresh()
        let reads = await fixture.reads
        #expect(reads == 0)
    }

    @Test func aMarkMadeElsewhereShowsWhileTheConversationStaysOpen() async throws {
        let r = try await rig()
        r.model.marks.pollInterval = 0.05
        r.model.setVisible(true)
        defer { r.model.setVisible(false) }
        _ = try await r.fixture.change(["op": "flag", "key": uid + ":reply", "conv": Self.conv, "at": 1_796_000_060.0, "kind": "missing"])
        try await waitOnMain({ r.model.openKeys(of: uid).contains("flagged:reply") }, sourceLocation: #_sourceLocation)
    }

    @Test func anotherConversationClosesThePanelAndItStaysClosedOnTheWayBack() async throws {
        let r = try await rig()
        try click(r.model)
        r.model.show(session: Self.other)
        try await waitOnMain({ r.model.phase == .ready && r.model.whole && r.model.session == Self.other }, sourceLocation: #_sourceLocation)
        r.model.show(session: Self.conv)
        try await waitOnMain({ r.model.phase == .ready && r.model.whole && r.model.session == Self.conv }, sourceLocation: #_sourceLocation)
        #expect(r.model.sheetFix.panel == nil)
    }

    @Test func aReplyMarkedEarlierComesUpPressed() async throws {
        let r = try await rig(seeded: true)
        try await waitOnMain({ r.model.openKeys(of: uid).contains("flagged:reply") }, sourceLocation: #_sourceLocation)
        try click(r.model)
        #expect(r.model.sheetFix.panel?.marked == true)
    }

    @Test func reRenderReadsTheConversationAgainAndSaysWhatTheFinderMadeOfIt() async throws {
        let r = try await rig()
        try click(r.model)
        await r.model.sheetFix.rerender()
        #expect(r.model.sheetFix.panel?.status == SheetFixModel.Status(text: "Drawn again: still no answer sheet.", bad: false))

        try FakeReaderData.write([conversation(["sheet": "sheetcv1:1796000060", "sheet_count": 2]), second()], to: r.folder)
        await r.model.sheetFix.rerender()
        #expect(r.model.sheetFix.panel?.status?.text == "Drawn again: it is an answer sheet with 2 questions.")
        #expect(r.model.sheetFix.panel?.line == "Not marked. It has an answer sheet with 2 questions.")
        #expect(r.model.sheetFix.panel?.markLabel == "Mark: this sheet is wrong")
        let count = await r.fixture.rerenders
        #expect(count == 2)
    }

    @Test func aReRenderAfterAClearReadsTheConversationUnderItsNewId() async throws {
        let r = try await rig()
        try click(r.model)
        let drawn = conversation(["sheet": "sheetcv1:1796000060", "sheet_count": 2])
        try FakeReaderData.write([FakeReaderData.Conversation(id: "sheetcv9", pane: drawn.pane, exchanges: drawn.exchanges)], to: r.folder)
        let file = r.folder.appendingPathComponent("index.json")
        let data = try Data(contentsOf: file)
        var index = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var entries = try #require(index["conversations"] as? [[String: Any]])
        entries[0]["ids"] = [Self.conv, "sheetcv9"]
        index["conversations"] = entries
        try JSONSerialization.data(withJSONObject: index).write(to: file, options: .atomic)
        await r.model.sheetFix.rerender()
        #expect(r.model.sheetFix.panel?.status == SheetFixModel.Status(text: "Drawn again: it is an answer sheet with 2 questions.", bad: false))
    }

    @Test func aReRenderDuringAPollDoesNotPutTheOlderTextBack() async throws {
        let r = try await rig()
        try click(r.model)
        func grown(to turns: Int) -> FakeReaderData.Conversation {
            let first = conversation()
            let more = (1..<turns).map { FakeReaderData.exchange(Self.conv, $0, at: 1_796_000_000 + Double($0) * 60, reply: "Done.", input: "Go on", steps: 0) }
            return FakeReaderData.Conversation(id: Self.conv, pane: first.pane, exchanges: first.exchanges + more)
        }
        var held = false, release = false
        r.model.afterBuild = {
            guard !held else { return }
            held = true
            while !release { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        try FakeReaderData.write([grown(to: 2), second()], to: r.folder)
        let poll = Task { await r.model.pollOnce() }
        try await waitOnMain({ held }, sourceLocation: #_sourceLocation)
        try FakeReaderData.write([grown(to: 3), second()], to: r.folder)
        let again = Task { await r.model.sheetFix.rerender() }
        try await Task.sleep(nanoseconds: 500_000_000)
        release = true
        await poll.value
        await again.value
        #expect(r.model.turnCount == 3)
    }

    /// A reader whose conversation changes while its pages are being built.
    struct SwitchingSheets: SheetFlagsBackend {
        let during: @Sendable () async -> Void
        func read() async throws -> Data { Data(#"{"flags":[]}"#.utf8) }
        func change(_ body: [String: Any]) async throws -> Data { Data(#"{"flags":[]}"#.utf8) }
        func rerender() async throws { await during() }
    }

    @Test func aReRenderThatFinishesAfterASwitchSaysNothing() async throws {
        let r = try await rig()
        let m = r.model
        m.sheetFix.backend = SwitchingSheets(during: { await m.show(session: SheetFixPanelTests.other) })
        try click(m)
        await m.sheetFix.rerender()
        m.show(session: Self.conv)
        try await waitOnMain({ m.phase == .ready && m.whole && m.session == Self.conv }, sourceLocation: #_sourceLocation)
        try click(m)
        #expect(m.sheetFix.panel?.status == nil)
    }

    @Test func aReRenderDuringAReloadWaitsForTheTextAndSaysWhatItDrew() async throws {
        let r = try await rig()
        let m = r.model
        m.sheetFix.backend = SwitchingSheets(during: { await m.reload() })
        try click(m)
        await m.sheetFix.rerender()
        try click(m)
        #expect(m.sheetFix.panel?.status == SheetFixModel.Status(text: "Drawn again: still no answer sheet.", bad: false))
    }

    /// A reader whose newest turns load and whose whole conversation does not.
    struct NewestOnly: ReaderSource {
        let inner: FolderReaderSource
        func index() async throws -> LiveIndex { try await inner.index() }
        func object(_ path: String) async throws -> Data { if path.hasPrefix("s/") { throw ReaderSourceError.status(500) }; return try await inner.object(path) }
    }

    @Test func aReRenderOfAConversationThatNeverFullyLoadedEndsAndSaysSo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sheet-fix-\(UUID().uuidString)")
        let small = conversation()
        // Over 600,000 bytes the files carry the newest turns on their own, which is what gets painted first.
        let big = FakeReaderData.Conversation(id: small.id, pane: small.pane, exchanges: small.exchanges, objectFields: ["pad": String(repeating: "x", count: 700_000)])
        try FakeReaderData.write([big], to: dir)
        let m = ReaderModel(source: NewestOnly(inner: FolderReaderSource(folder: dir)), cacheDir: nil)
        m.marks.backend = FixtureMarks()
        m.sheetFix.backend = FixtureSheetFlags()
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: Self.conv)
        try await waitOnMain({ m.phase == .ready }, sourceLocation: #_sourceLocation)
        #expect(!m.whole)
        try click(m)
        await m.sheetFix.rerender()
        #expect(m.sheetFix.panel?.status == SheetFixModel.Status(text: "Could not draw it again: the conversation could not be read again", bad: true))
    }

    @Test func aRefusedReRenderSaysWhy() async throws {
        let r = try await rig()
        try click(r.model)
        await r.fixture.failRerender("the build is busy")
        await r.model.sheetFix.rerender()
        #expect(r.model.sheetFix.panel?.status == SheetFixModel.Status(text: "Could not draw it again: the build is busy", bad: true))
    }

    @Test func withWritesOffNothingIsSent() async throws {
        let r = try await rig()
        r.model.marks.writesEnabled = false
        try click(r.model)
        #expect(r.model.sheetFix.panel?.writable == false)
        await r.model.sheetFix.setMarked(true)
        await r.model.sheetFix.rerender()
        let sent = await r.fixture.changes
        let count = await r.fixture.rerenders
        #expect(sent.isEmpty && count == 0)
    }

    /// A Watch column (ROADMAP N140) has the marks, so it has the Sheet button. It holds no writer of its own: it writes with the one its marks are lent.
    @Test func aReaderThatFollowsTheMarksWritesItsSheetMarkWithTheLentWriter() async throws {
        let r = try await rig()
        let writer = FixtureReaderWriter()
        let column = ReaderModel(source: r.model.source, cacheDir: nil)
        column.marks.follow(r.model.marks) { writer }
        #if os(macOS)
        column.controller.container.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
        #endif
        column.show(session: Self.conv)
        try await waitOnMain({ column.phase == .ready && column.whole }, sourceLocation: #_sourceLocation)
        try click(column)
        #expect(column.sheetFix.panel?.writable == true, "the panel's buttons are live")
        await column.sheetFix.setMarked(true)
        let routes = await writer.calls.map(\.route)
        #expect(routes == ["sheet-flags"], "the mark went through the lent writer")
        r.model.marks.writesEnabled = false
        #expect(column.sheetFix.panel?.writable == false, "the writes switch reaches the column's panel")
    }

    /// The real backend's routes, on a writer that records them: the reader's `sheet-flags` and `rerender`.
    @Test func theWritesGoToTheReadersTwoRoutes() async throws {
        let writer = FixtureReaderWriter()
        let live = LiveSheetFlagsBackend(reader: nil, writer: writer)
        _ = try await live.change(SheetFix.unflag("u1234567"))
        try await live.rerender()
        let calls = await writer.calls
        #expect(calls.map(\.route) == ["sheet-flags", "rerender"])
        #expect(calls.map { String(decoding: $0.body, as: UTF8.self) } == [#"{"key":"u1234567:reply","op":"unflag"}"#, "{}"])
    }
}
