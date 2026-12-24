import Testing
import Foundation
import Combine
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Another machine's conversation in the native reader (multi-machine slice X1): it is read, it says which machine it is on and how that machine is,
/// and nothing in it acts on this one. Made-up conversations in a temporary folder, a stand-in writer and sender, no network but a loopback stand-in.
@Suite("Native reader: other machines", .serialized) @MainActor struct MachinesDisplayTests {
    typealias FX = FakeReaderData
    nonisolated static let localID = "00000000-0000-4000-8000-00000000fa0a"
    /// 14:10 UTC: half an hour before the made-up index was built.
    static let utc = TimeZone(secondsFromGMT: 0)!

    /// This machine's conversation with the same words as the far one, so what one draws and the other does not is the machine's doing.
    static var local: FX.Conversation {
        .init(id: localID, pane: "far-review", exchanges: FX.farExchanges(id: localID), outputs: FX.farOutputs(id: localID), entryFields: ["pane": ["label": "far-review", "live": true]])
    }

    static var machines: [MachineStatus] {
        get throws {
            let data = try JSONSerialization.data(withJSONObject: ["machines": FX.fixtureMachines(), "conversations": [Any]()])
            return try JSONDecoder().decode(LiveIndex.self, from: data).machines
        }
    }

    func folder(_ convs: [FX.Conversation]? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-far-\(UUID().uuidString)")
        try FX.write(convs ?? [Self.local] + FX.farConversations(), to: dir, machines: FX.fixtureMachines())
        return dir
    }

    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    /// Every link a built turn carries.
    func links(_ t: TurnText) -> [String] { t.links }

    /// What would act on this machine: a file link, or a button for a mark, the bar or a sheet.
    func acting(_ links: [String]) -> [String] {
        links.filter { link in
            guard let url = URL(string: link), let action = ReaderAction(url) else { return false }
            switch action {
            case .file: return true
            case .turn(let name, _): return ["pin", "hide", "queue", "reply", "sheet"].contains(name)
            default: return false
            }
        }
    }

    /// The links in the text on screen.
    func shown(_ m: ReaderModel) -> [String] {
        var out: [String] = []
        let storage = m.controller.storage
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, _, _ in
            if let url = v as? URL { out.append(url.absoluteString) } else if let s = v as? String { out.append(s) }
        }
        return out
    }

    // MARK: Which machine a turn is on

    @Test func aListedConversationIsReadAsItsMachines() async throws {
        let source = FolderReaderSource(folder: try folder())
        let index = try await source.index()
        let far = try #require(index.entry(forSession: FX.farSession)), local = try #require(index.entry(forSession: Self.localID))
        #expect(far.machine == FX.farUpMachine && far.object == "m/\(FX.farUpMachine)/s/\(FX.farSession).json" && far.paneStatus == "working")
        let farTurns = try await source.conversation(of: far).turns
        let localTurns = try await source.conversation(of: local).turns
        #expect(!farTurns.isEmpty && farTurns.allSatisfy { $0.machine == FX.farUpMachine })
        #expect(!localTurns.isEmpty && localTurns.allSatisfy { $0.machine == nil })
        // The machine is part of what a text is built from: a far turn cached with its buttons is built again.
        var asLocal = farTurns[0]
        asLocal.machine = nil
        #expect(asLocal.hash != farTurns[0].hash)
    }

    // MARK: The text

    /// The names of the turn buttons among the links.
    func buttons(_ links: [String]) -> Set<String> {
        Set(links.compactMap { link in
            guard let url = URL(string: link), case .turn(let name, _)? = ReaderAction(url) else { return nil }
            return ["pin", "hide", "queue", "reply", "sheet"].contains(name) ? name : nil
        })
    }

    @Test func aFarTurnDrawsItsOwnButtonsAndNoOtherLinkThatActsHere() async throws {
        let source = FolderReaderSource(folder: try folder())
        let index = try await source.index()
        let far = try await source.conversation(of: try #require(index.entry(forSession: FX.farSession))).turns
        let local = try await source.conversation(of: try #require(index.entry(forSession: Self.localID))).turns
        // Every open form too: the whole reply, its runs of steps. A far turn links only the files it lists itself, so the one that lists none
        // links no path, though its words name one.
        for open: Set<String> in [[], ["reply", "message", "run:0", "run:0:all"]] {
            for t in far {
                let drawn = links(TurnTextMaker.make(t, open: open))
                let listed = Set((t.documents + t.inputDocuments).map(\.path))
                let files = drawn.compactMap { link -> String? in if case .file(let path)? = URL(string: link).flatMap(ReaderAction.init) { return path }; return nil }
                #expect(files.allSatisfy(listed.contains) && (files.isEmpty || !listed.isEmpty), "\(t.uid) \(open) \(files)")
                #expect(buttons(drawn) == ["pin", "hide", "queue", "reply"], "no answer sheet: \(t.uid) \(open) \(buttons(drawn))")
            }
        }
        #expect(far[1].documents.isEmpty && far[0].documents.count == 2, "one turn lists no file")
        // The same words on this machine do link them, so the check above is not of a text that had none.
        let here = local.flatMap { links(TurnTextMaker.make($0)) }
        #expect(acting(here).contains(ReaderAction.file(FX.farPath).link) && acting(here).contains(ReaderAction.file(FX.farDataPath).link))
        #expect(acting(here).contains { $0.contains("a=pin") } && acting(here).contains { $0.contains("a=reply") })
        // The asks box draws its rows with the reply's rules in a builder of its own.
        let ask = far[1]
        #expect(AskBox.rows(for: ask) != nil, "the far conversation has an asks box")
        #expect(TurnTextMaker.make(ask).text.contains(FX.farPath), "the path is still read")
        // The folded forms a find or a click opens are built apart from the turn's text.
        for t in far {
            for d in FoldText.details(turn: t, open: []) {
                for drawn in [links(d.target), links(d.actual)] { #expect(!buttons(drawn).contains("sheet"), "\(t.uid)") }
            }
        }
    }

    @Test func aTurnCachedBeforeFarButtonsIsBuiltAgain() {
        let turn = Turn(uid: "u1", at: 1, message: "m", reply: "r", replyAt: 2)
        #expect(turn.hash != turn.hash(version: "l2c-9+c5+d1+c3+q2+q3+q10+q8+q6+q3b+q9"))
    }

    @Test func theBackgroundCacheKeepsAFarTurnAsTheScreenDrawsIt() async throws {
        let dir = try folder(), cache = FileManager.default.temporaryDirectory.appendingPathComponent("reader-far-cache-\(UUID().uuidString)")
        let source = FolderReaderSource(folder: dir)
        let warmer = CacheWarmer(source: source, dir: cache)
        await warmer.warm(sessions: [FX.farSession, Self.localID])
        let index = try await source.index()
        let far = try #require(index.entry(forSession: FX.farSession)), local = try #require(index.entry(forSession: Self.localID))
        let farKept = BuildCache.load(ReaderModel.cacheFolder(in: cache, withMarks: true), id: far.cacheKey)
        let localKept = BuildCache.load(ReaderModel.cacheFolder(in: cache, withMarks: true), id: local.cacheKey)
        #expect(farKept.count == 3 && localKept.count == 3)
        #expect(farKept.values.allSatisfy { !buttons(links($0)).contains("sheet") })
        #expect(farKept.values.contains { buttons(links($0)) == ["pin", "hide", "queue", "reply"] }, "the reader's own buttons, as the screen draws them")
        #expect(localKept.values.contains { !acting(links($0)).isEmpty })
    }

    // MARK: The words

    @Test func aMachinesStateIsSaidInThePagesWords() throws {
        let m = try Self.machines
        #expect(FarRules.label(of: FX.farUpMachine, in: m) == "lab-1" && FarRules.label(of: "unlisted", in: m) == "unlisted")
        #expect(FarRules.isUp(nil, in: m) && FarRules.isUp(FX.farUpMachine, in: m) && FarRules.isUp("unlisted", in: m))
        #expect(!FarRules.isUp(FX.farDownMachine, in: m) && !FarRules.isUp(FX.farOldMachine, in: m))
        #expect(FarRules.trouble(FX.farUpMachine, in: m, timeZone: Self.utc) == nil)
        #expect(FarRules.trouble(FX.farDownMachine, in: m, timeZone: Self.utc) == "lab-2 is not reachable since 14:10")
        #expect(FarRules.trouble(FX.farOldMachine, in: m, timeZone: Self.utc) == "lab-3 needs an update")
        #expect(FarRules.unknownWords(FX.farDownMachine, in: m, timeZone: Self.utc) == "unknown since 14:10")
        #expect(FarRules.unknownWords(FX.farOldMachine, in: m, timeZone: Self.utc) == "unknown")
        #expect(FarRules.unknownWords(FX.farUpMachine, in: m, timeZone: Self.utc) == nil)
        #expect(["working", "blocked", "done", "idle", "other"].map { FarRules.stateWord($0) } == ["Working", "Waiting for you", "Done", "Idle", "Unknown"])
        #expect(FarRules.stateWord(nil) == nil && FarRules.stateWord("") == nil)
        #expect(FarRules.sendReason(FX.farUpMachine, in: m, timeZone: Self.utc) == nil && FarRules.uploadReason(FX.farUpMachine, in: m) == nil)
        #expect(FarRules.sendReason(FX.farDownMachine, in: m, timeZone: Self.utc) == "lab-2 is not reachable since 14:10: Send is off, nothing is queued.")
        #expect(FarRules.sendReason(FX.farOldMachine, in: m, timeZone: Self.utc) == "lab-3 needs an update before it can take a Send from here. Copy still works.")
        #expect(FarRules.sheetLine(FX.farUpMachine, in: m, timeZone: Self.utc) == "The answer sheet of a conversation on lab-1 is sent from the web reader page.")
        #expect(FarRules.sheetLine(FX.farDownMachine, in: m, timeZone: Self.utc) == "lab-2 is not reachable since 14:10. Nothing is queued for it.")
        // Why a star, a pin or a hidden part cannot change there: the page's three lines (`keptReason`).
        #expect(FarRules.keptReason(nil, "a star", in: m) == nil)
        #expect(FarRules.keptReason(FX.farUpMachine, "a star", in: m) == nil && FarRules.keptReason(FX.farUpMachine, "what is hidden", cap: "hidden", in: m) == nil)
        #expect(FarRules.keptReason(FX.farDownMachine, "a pin", in: m, timeZone: Self.utc) == "lab-2 is not reachable since 14:10, so a pin cannot change now.")
        #expect(FarRules.keptReason(FX.farOldMachine, "a star", in: m) == "lab-3 needs an update before a star can change there.")
        #expect(FarRules.keptReason("unlisted", "a star", in: m) == "unlisted needs an update before a star can change there.")
        let older = [MachineStatus(id: "lab-4", status: .up, caps: ["send"])]
        #expect(FarRules.keptReason("lab-4", "what is hidden", cap: "hidden", in: older) == "lab-4's copy of the node is older than this one and cannot keep what is hidden yet: copy it again.")
        #expect(FarRules.chipHelp(FX.farUpMachine, in: m, timeZone: Self.utc) == "This conversation is on lab-1.")
        #expect(FarRules.chipHelp(FX.farDownMachine, in: m, timeZone: Self.utc) == "This conversation is on lab-2. lab-2 is not reachable since 14:10.")
        // A node that started while the machine was down never saw it stop.
        let never = [MachineStatus(id: "lab-4", status: .down)]
        #expect(FarRules.trouble("lab-4", in: never, timeZone: Self.utc) == "lab-4 is not reachable")
        #expect(FarRules.unknownWords("lab-4", in: never, timeZone: Self.utc) == "unknown")
    }

    @Test func thePickerLeadsWithTheMachineAndSaysWhatItLastGave() async throws {
        let index = try await FolderReaderSource(folder: try folder()).index()
        var asked: [String] = []
        let sections = PickerRules.sections(index.conversations, starred: [], machines: index.machines, timeZone: Self.utc) { e in asked.append(e.id); return "working here" }
        let rows = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.id, $0.text) })
        #expect(rows[FX.farSession] == "lab-1 · Working · far-review · 3 turns · 1 need you")
        #expect(rows[FX.farIdleSession] == "lab-1 · Idle · far-notes · 4 turns")
        #expect(rows[FX.farDownSession] == "lab-2 · unknown since 14:10 · far-build · 3 turns")
        // The same label on two machines is two places, not twins; the app's own agents are asked about this machine only.
        #expect(rows[Self.localID] == "working here · far-review · 3 turns")
        #expect(asked == [Self.localID])
    }

    // MARK: The model

    func model(_ convs: [FX.Conversation]? = nil, source: ReaderSource? = nil, session: String = FX.farSession) async throws -> (ReaderModel, FixtureReaderWriter, FixtureSender) {
        let writer = FixtureReaderWriter(), sender = FixtureSender()
        let m = ReaderModel(source: try source ?? FolderReaderSource(folder: folder(convs)), cacheDir: nil)
        m.writer = writer
        m.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sender)
        m.bar?.onTurnOn = {}
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: session)
        try await until { m.phase == .ready && m.whole && m.session == session }
        m.controller.settle()
        return (m, writer, sender)
    }

    @Test func nothingInAFarConversationIsSentOrChangedOnThisMachine() async throws {
        let (m, writer, sender) = try await model()
        let bar = try #require(m.bar)
        #expect(m.farMachine == FX.farUpMachine && m.machines.count == 4)
        #expect(m.turnCount == 3)
        // The bar sends to that machine (slice X2) and to nothing else.
        bar.text = "are you there"
        #expect(bar.disabledReason == nil && bar.canSend && bar.boxEnabled)
        #expect(bar.toLine == "To far-review on lab-1 \u{00B7} working")
        // A turn's Reply points the bar at it.
        let first = FX.uid(FX.farSession, 0)
        let link = "conn-reader:turn?a=reply"
        let at = try #require(m.controller.offset(ofLink: link, inTurn: first))
        #expect(m.controller.activate(link: link, atOffset: at) && bar.target != nil)
        bar.dropPointer()
        #expect(await writer.calls.isEmpty, "nothing was posted")
        let localCalls = await sender.calls.count, awayCalls = await sender.farCalls.count
        #expect(localCalls == 0 && awayCalls == 0, "nothing was sent")
        // The step sheet: its output is that machine's, and "Ask about this" does nothing.
        m.openStep(0, atTurn: m.controller.uids.firstIndex(of: first) ?? 0)
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        #expect(m.sheetContent?.output.contains { if case .code(let text, _) = $0 { return text.contains("12 passed") }; return false } == true)
        m.askAboutStep()
        #expect(bar.target == nil)
        m.closeStep()
        // Back to this machine: the bar is as it was.
        m.show(session: Self.localID)
        try await until { m.phase == .ready && m.whole && m.session == Self.localID }
        #expect(m.farMachine == nil && bar.boxEnabled && bar.disabledReason == nil && m.canStar)
        #expect(acting(shown(m)).isEmpty == false)
    }

    /// A source whose index and far objects can be changed under the reader, as a machine that goes and comes back.
    final class AwaySource: ReaderSource, @unchecked Sendable {
        private let inner: FolderReaderSource
        private let lock = NSLock()
        private var _down = false, _noCopy = false, _noList = false, _gone = false, _here = false, _reads = 0, _waiting = 0, _cancelled = 0
        private var _hang: Hang?
        /// Which reads wait until their task is cancelled, as a slow request does when the reader leaves the screen.
        enum Hang { case list, object }
        init(_ inner: FolderReaderSource) { self.inner = inner }
        var down: Bool { get { lock.withLock { _down } } set { lock.withLock { _down = newValue } } }
        var noCopy: Bool { get { lock.withLock { _noCopy } } set { lock.withLock { _noCopy = newValue } } }
        /// The list cannot be read: the reader itself does not answer.
        var noList: Bool { get { lock.withLock { _noList } } set { lock.withLock { _noList = newValue } } }
        /// The far conversation is no longer in its machine's list.
        var gone: Bool { get { lock.withLock { _gone } } set { lock.withLock { _gone = newValue } } }
        /// The list gives the far session as this Mac's own.
        var here: Bool { get { lock.withLock { _here } } set { lock.withLock { _here = newValue } } }
        var hang: Hang? { get { lock.withLock { _hang } } set { lock.withLock { _hang = newValue } } }
        var reads: Int { lock.withLock { _reads } }
        /// How many reads have begun to wait, and how many of those were cancelled.
        var waiting: Int { lock.withLock { _waiting } }
        var cancelled: Int { lock.withLock { _cancelled } }
        private func wait(_ kind: Hang) async throws {
            guard hang == kind else { return }
            lock.withLock { _waiting += 1 }
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { lock.withLock { _cancelled += 1 }; throw error }
        }
        func index() async throws -> LiveIndex {
            try await wait(.list)
            if noList { throw ReaderSourceError.status(503) }
            let i = try await inner.index()
            var conversations = i.conversations
            if gone { conversations.removeAll { $0.id == FX.farSession } }
            if here { conversations = conversations.map { $0.id == FX.farSession ? LiveIndex.Entry(id: $0.id, object: "s/\(MachinesDisplayTests.localID).json", stamp: $0.stamp) : $0 } }
            let machines = down ? i.machines.map { m in m.id == FX.farUpMachine ? MachineStatus(id: m.id, status: .down, since: FX.farDownSince) : m } : i.machines
            return LiveIndex(asOf: i.asOf, conversations: conversations, machines: machines)
        }
        func object(_ path: String) async throws -> Data {
            lock.withLock { _reads += 1 }
            try await wait(.object)
            if noCopy && path.hasPrefix("m/") { throw ReaderSourceError.status(503) }
            return try await inner.object(path)
        }
    }

    @Test func aFarConversationIsReadAgainWhenItsMachineComesBack() async throws {
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        let (m, _, _) = try await model(source: source)
        let start = source.reads
        await m.pollOnce()
        #expect(source.reads == start, "nothing moved, nothing is read")
        source.down = true
        await m.pollOnce()
        #expect(source.reads == start && m.bar?.disabledReason?.contains("is not reachable since") == true)
        source.down = false
        await m.pollOnce()
        #expect(source.reads == start + 1, "read once more")
        await m.pollOnce()
        #expect(source.reads == start + 1)
    }

    /// The far conversation's stamp moves in the list, as when the machine lists a newer version of it.
    func moveStamp(_ folder: URL, to stamp: String) throws {
        let url = folder.appendingPathComponent("index.json")
        var index = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var conversations = try #require(index["conversations"] as? [[String: Any]])
        let i = try #require(conversations.firstIndex { $0["id"] as? String == FX.farSession })
        conversations[i]["stamp"] = stamp
        index["conversations"] = conversations
        try JSONSerialization.data(withJSONObject: index).write(to: url)
    }

    /// The far conversation's pane changes state in the list with nothing new in the conversation.
    func setPane(_ folder: URL, status: String) throws {
        let url = folder.appendingPathComponent("index.json")
        var index = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var conversations = try #require(index["conversations"] as? [[String: Any]])
        let i = try #require(conversations.firstIndex { $0["id"] as? String == FX.farSession })
        var pane = try #require(conversations[i]["pane"] as? [String: Any])
        pane["status"] = status
        conversations[i]["pane"] = pane
        index["conversations"] = conversations
        try JSONSerialization.data(withJSONObject: index).write(to: url)
    }

    @Test func sendFollowsTheFarPaneWhenNothingElseChanged() async throws {
        let folder = try folder()
        let source = AwaySource(FolderReaderSource(folder: folder))
        let (m, _, _) = try await model(source: source)
        let bar = try #require(m.bar)
        bar.text = "are you there"
        let reads = source.reads
        #expect(bar.disabledReason == nil)
        try setPane(folder, status: "blocked")
        await m.pollOnce()
        #expect(bar.disabledReason != nil && !bar.canSend, "a permission prompt comes with nothing new in the conversation")
        try setPane(folder, status: "idle")
        await m.pollOnce()
        #expect(bar.disabledReason == nil && bar.canSend && bar.toLine == "To far-review on lab-1 \u{00B7} idle")
        #expect(source.reads == reads, "the conversation is not read again for it")
    }

    @Test func aKeptCopyGivenWhileTheMachineAnswersIsReadAgain() async throws {
        // When the node's read of the machine fails it answers with the copy it kept, and only a header says so.
        let folder = try folder()
        let server = try await FakeReaderServer.start(folder: folder)
        defer { server.stop() }
        func reads() -> Int { server.seen.filter { $0.path.contains("/m/") }.count }
        // The conversation is opened from a kept copy.
        server.keptFar = true
        let m = ReaderModel(source: HTTPReaderSource(base: server.base), cacheDir: nil)
        m.show(session: FX.farSession)
        try await until { m.phase == .ready && m.whole }
        var seen = reads()
        await m.pollOnce()
        #expect(reads() == seen + 1, "a kept copy is read again")
        server.keptFar = false
        await m.pollOnce()
        #expect(reads() == seen + 2, "and again, until a current one comes")
        await m.pollOnce()
        #expect(reads() == seen + 2, "a current one is not read again")
        // A newer version is listed, and its read is answered with the old copy.
        server.keptFar = true
        try moveStamp(folder, to: "moved")
        seen = reads()
        await m.pollOnce()
        #expect(reads() == seen + 1, "the stamp moved")
        server.keptFar = false
        await m.pollOnce()
        #expect(reads() == seen + 2, "what came was the kept copy, so it is read again")
        await m.pollOnce()
        #expect(reads() == seen + 2)
    }

    @Test func leavingAFarConversationCancelsTheReadStillUnderWay() async throws {
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        source.hang = .object
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: FX.farSession)
        try await until { source.waiting == 1 }
        source.hang = nil
        m.show(session: Self.localID)
        try await until { source.cancelled == 1 }
        try await until { m.phase == .ready && m.whole && m.session == Self.localID }
        // A column that is closed while its read is under way lets it go too.
        source.hang = .object
        let column = ReaderModel(source: source, cacheDir: nil)
        column.show(session: FX.farSession)
        try await until { source.waiting == 2 }
        column.release()
        try await until { source.cancelled == 2 }
    }

    @Test func twoReadsOfASilentMachineDoNotHoldUpThisMacsOwn() async throws {
        let server = try await FakeReaderServer.start(folder: try folder())
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        _ = try await source.index()  // the token is in hand
        server.holdFar = true
        // Two Watch columns on a machine that fell silent.
        let far = (0..<2).map { _ in Task { _ = try? await source.object("m/lab-1/s/\(FX.farSession).json") } }
        defer { far.forEach { $0.cancel() } }
        try await until { server.seen.filter { $0.path.contains("/m/") }.count == 2 }
        let start = Date()
        _ = try await source.object("s/\(Self.localID).json")
        #expect(Date().timeIntervalSince(start) < 5, "this Mac's own read waited for the silent machine's")
    }

    @Test func anAwayMachinesConversationIsNoFaultOfThisReaderOnTheLinkLadder() async throws {
        let (m, source) = try await failed(down: true)
        #expect(m.readerFault == nil, "\(m.readerFault ?? "")")
        // A conversation of this Mac that could not be had is this reader's failure.
        source.noList = true
        let here = ReaderModel(source: source, cacheDir: nil)
        here.show(session: Self.localID)
        try await until { if case .failed = here.phase { return true }; return false }
        #expect(here.readerFault != nil)
    }

    @Test func theLinkLadderGivesTheSyncedLinesReasonForAFarConversation() async throws {
        // The machine is away, then this Mac's own reader stops answering: the hop's fault is this reader's.
        let (away, source) = try await failed(down: true)
        source.noList = true
        away.noteSyncFailure("HTTP 503", Date().addingTimeInterval(-10))
        await away.pollOnce()
        #expect(away.syncFailing && away.readerFault == "HTTP 503", "\(away.readerFault ?? "none")")
        // The machine answers and its conversation cannot be read: the fault names the machine.
        let (up, _) = try await failed(down: false)
        up.noteSynced()
        up.noteSyncFailure("lab-1: HTTP 503", Date().addingTimeInterval(-10))
        await up.pollOnce()
        #expect(up.syncFailing && up.readerFault == "lab-1: HTTP 503", "\(up.readerFault ?? "none")")
    }

    @Test func aFarConversationWithNoCopyNamesItsMachine() async throws {
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        source.down = true
        source.noCopy = true
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: FX.farSession)
        try await until { if case .failed = m.phase { return true }; return false }
        guard case .failed(let words) = m.phase else { return }
        #expect(words.hasPrefix("Could not load this: lab-1 is not reachable since ") && !words.contains("503"), "\(words)")
        // The index was read: this reader is not offline, and its Synced line says no HTTP code.
        #expect(m.header.failedSince == nil && !m.syncFailing && !m.badgeOffline, "\(m.syncLine)")
    }

    @Test func aFarReadThatFailsWhileItsMachineAnswersIsSaidWithItsName() async throws {
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        let (m, _, _) = try await model(source: source)
        source.down = true
        await m.pollOnce()
        // The machine answers again, its conversation cannot be read yet.
        source.down = false
        source.noCopy = true
        let reads = source.reads
        await m.pollOnce()
        #expect(source.reads == reads + 1 && m.phase == .ready)
        // Said once it has lasted, as any read that fails, and by the machine's name.
        #expect(m.header.failure == "lab-1: HTTP 503" && !m.syncFailing)
        // The machine stops answering: the chip and the bar's line say it, and this reader is not offline.
        source.down = true
        await m.pollOnce()
        #expect(m.header.failedSince == nil && !m.badgeOffline)
    }

    /// A reader on a far conversation that could not be read: the machine listed as up or away, and no copy to give.
    func failed(down: Bool) async throws -> (ReaderModel, AwaySource) {
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        source.down = down
        source.noCopy = true
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: FX.farSession)
        try await until { if case .failed = m.phase { return true }; return false }
        return (m, source)
    }

    @Test(arguments: [true, false]) func aFailedFarConversationDoesNotChangeAtEveryPoll(down: Bool) async throws {
        let (m, source) = try await failed(down: down)
        let notice = m.phase
        var changes: [String] = []
        let phases = m.$phase.dropFirst().sink { changes.append("\($0)") }
        let machines = m.$farMachine.dropFirst().sink { changes.append("machine \($0 ?? "nil")") }
        await m.pollOnce()
        await m.pollOnce()
        #expect(changes.isEmpty && m.phase == notice && m.farMachine == FX.farUpMachine, "\(changes)")
        phases.cancel(); machines.cancel()
        // It can be read again: opened.
        source.down = false
        source.noCopy = false
        await m.pollOnce()
        try await until { m.phase == .ready && m.whole }
        #expect(m.farMachine == FX.farUpMachine)
    }

    @Test func aFailedFarConversationShowsTheKeptCopyOnceTheNodeGivesIt() async throws {
        // The node says "up" for a while after a machine falls silent, so the first read can fail then.
        let (m, source) = try await failed(down: false)
        source.down = true
        source.noCopy = false
        await m.pollOnce()
        try await until { m.phase == .ready && m.whole }
        #expect(m.farMachine == FX.farUpMachine && m.turnCount == 3)
    }

    @Test func aFailedFarConversationsNoticeNamesTheMachineOnceItIsKnownToBeAway() async throws {
        let (m, source) = try await failed(down: false)
        #expect(m.phase == .failed("Could not load this: HTTP 503"))
        source.down = true
        await m.pollOnce()
        guard case .failed(let words) = m.phase else { Issue.record("\(m.phase)"); return }
        #expect(words.hasPrefix("Could not load this: lab-1 is not reachable since "), "\(words)")
        #expect(m.header.failedSince == nil && !m.badgeOffline)
    }

    @Test func aFailedFarConversationItsMachineNoLongerListsIsNotLeftOnThatMachinesNotice() async throws {
        let (m, source) = try await failed(down: true)
        let notice = m.phase
        // The machine is back, and its new list has no such session.
        source.down = false
        source.gone = true
        await m.pollOnce()
        try #require(m.phase != notice, "\(m.phase)")
        try await until { m.phase == .missing }
        #expect(m.farMachine == nil && m.header.failedSince == nil)
    }

    @Test func aFailedFarSessionThatIsNowThisMacsOwnIsOpenedAsSuch() async throws {
        let (m, source) = try await failed(down: true)
        source.here = true
        await m.pollOnce()
        try await until { m.phase == .ready && m.whole }
        #expect(m.farMachine == nil && m.turnCount == 3)
    }

    @Test func aNoticeThatTheListCouldNotBeReadDoesNotStayOnceItCanBe() async throws {
        // This Mac's sessions too: the reader did not answer when a session it does not list was chosen.
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        source.noList = true
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: "00000000-0000-4000-8000-00000000ffff")
        try await until { if case .failed = m.phase { return true }; return false }
        let notice = m.phase
        source.noList = false
        await m.pollOnce()
        try #require(m.phase != notice, "\(m.phase)")
        try await until { m.phase == .missing }
    }

    /// One look whose read is still under way when the reader leaves the screen, which cancels the look's task.
    func cutShort(_ m: ReaderModel, _ source: AwaySource) async throws {
        let before = source.waiting
        let look = Task { await m.pollOnce() }
        try await until { source.waiting > before }
        look.cancel()
        await look.value
    }

    @Test func aReadOfAFailedConversationCutShortByLeavingTheScreenIsNotAFailure() async throws {
        let (m, source) = try await failed(down: false)
        let notice = m.phase
        source.hang = .object
        try await cutShort(m, source)
        #expect(m.phase == notice && m.header.failure == "lab-1: HTTP 503", "\(m.phase) \(m.header.failure ?? "")")
    }

    @Test func aReadOfTheConversationOnScreenOrOfTheListCutShortIsNotAFailureEither() async throws {
        let source = AwaySource(FolderReaderSource(folder: try folder()))
        let (m, _, _) = try await model(source: source)
        // The machine went and came back, so its conversation is read again at the next look.
        source.down = true
        await m.pollOnce()
        source.down = false
        source.hang = .object
        try await cutShort(m, source)
        #expect(m.header.failedSince == nil, "\(m.header.failure ?? "")")
        source.hang = .list
        try await cutShort(m, source)
        #expect(m.header.failedSince == nil, "\(m.header.failure ?? "")")
    }

    @Test func messageAboutThisFileIsNotOfferedForAFarConversation() async throws {
        let (m, _, _) = try await model()
        #expect(!m.canMessageAboutDocument)
        m.show(session: Self.localID)
        try await until { m.phase == .ready && m.whole && m.session == Self.localID }
        #expect(m.canMessageAboutDocument)
    }

    @Test func aSheetListedForAFarConversationIsNotOfferedAndCannotSend() async throws {
        // The reader lists no far sheet to this app today: this is the app's own guard, for the day it does.
        let far = FX.Conversation(id: FX.farSession, pane: "far-review", exchanges: FX.farExchanges(id: FX.farSession), answerSheets: [SheetEnv.sheet()], machine: FX.farUpMachine)
        let (m, _, sender) = try await model([Self.local, far])
        #expect(!m.hasAnswerSheet)
        m.openNewestAnswerSheet()
        #expect(!m.answerSheet.isOpen)
        // Opened all the same, its Send stays off and posts nothing.
        m.answerSheet.open("")
        await m.answerSheet.opened()
        m.answerSheet.pick("A1", "a")
        #expect(!m.answerSheet.message.isEmpty)
        #expect(m.answerSheet.sendReason == "The answer sheet of a conversation on lab-1 is sent from the web reader page.")
        #expect(!m.answerSheet.canSend)
        m.answerSheet.send()
        try await Task.sleep(nanoseconds: 100_000_000)
        let sheetCalls = await sender.calls.count, farCalls = await sender.farCalls.count
        #expect(sheetCalls == 0 && farCalls == 0, "nothing was sent")
    }

    @Test func anObjectUnderAMachinesFolderIsThatMachinesWhateverTheFieldSays() throws {
        func machines(_ extra: [String: Any], object: String) throws -> [String?] {
            var entry: [String: Any] = ["id": FX.farSession, "object": object, "stamp": "1"]
            for (k, v) in extra { entry[k] = v }
            let data = try JSONSerialization.data(withJSONObject: ["conversations": [entry]])
            return try JSONDecoder().decode(LiveIndex.self, from: data).conversations.map(\.machine)
        }
        let far = "m/lab-1/s/\(FX.farSession).json", here = "s/\(FX.farSession).json"
        // No field, or one that is no machine id: the path says whose it is, so it is never taken for this machine's.
        let unsaid: [[String: Any]] = [[:], ["machine": "UP"], ["machine": 7], ["machine": NSNull()]]
        for extra in unsaid { #expect(try machines(extra, object: far) == ["lab-1"], "\(extra)") }
        #expect(try machines(["machine": "lab-1"], object: far) == ["lab-1"])
        // Two names for one conversation: the entry is left out.
        #expect(try machines(["machine": "lab-2"], object: far) == [])
        // A machine's folder that names no machine, which the reader never writes: left out, never taken for this machine's.
        for extra in unsaid + [["machine": "lab-1"]] { #expect(try machines(extra, object: "m/UP/s/\(FX.farSession).json") == [], "\(extra)") }
        #expect(try machines([:], object: here) == [nil])
    }

    // MARK: The reader's routes

    @Test func aFarConversationsStepOutputsAreAskedOfItsMachine() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("reader-far-route-\(UUID().uuidString)")
        let live = scratch.appendingPathComponent("live")
        try FX.write([Self.local], to: live)
        let server = try await FakeReaderServer.start(folder: live)
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        _ = try await source.stepOutputs(conversation: Self.localID, machine: FX.farUpMachine)
        _ = try await source.stepOutputs(conversation: Self.localID, machine: nil)
        let asked = server.seen.filter { $0.path == "/api/transcript-reader/steps" }.map { $0.query ?? "" }
        #expect(asked == ["conv=\(Self.localID)&machine=lab-1", "conv=\(Self.localID)"])
        for bad in ["", "a b", "x&y=1", "UP", "../x"] {
            await #expect(throws: ReaderSourceError.badPath(bad)) { _ = try await source.stepOutputs(conversation: Self.localID, machine: bad) }
        }
        #expect(server.seen.filter { $0.path == "/api/transcript-reader/steps" }.count == 2, "a machine that is no id is never asked")
    }
}
