// The header on the reader's model (parity slice Q4): Close waits for the reader's rebuild, and nothing of the conversation shown before stands for the one
// on its way. Made-up conversations in a temporary folder, a stand-in writer, and no network.
import Foundation
import Testing
@testable import ConnReader

@Suite("Native reader: the header's actions", .serialized) @MainActor struct HeaderModelTests {
    typealias FX = FakeReaderData

    /// Records how long it was asked to wait; with `unanswered`, gives the answer of a request nobody replied to.
    private actor TimedWriter: ReaderWriter {
        private(set) var waits: [TimeInterval?] = []
        let unanswered: Bool
        let takes: UInt64
        /// The folder the reader rebuilds with nothing left on its list, before it answers.
        let empties: URL?
        init(unanswered: Bool = false, takes: UInt64 = 0, empties: URL? = nil) { self.unanswered = unanswered; self.takes = takes; self.empties = empties }
        func post(_ route: String, json: [String: Any], maxBytes: Int, timeout: TimeInterval?) async throws -> ReaderReply {
            waits.append(timeout)
            if takes > 0 { try? await Task.sleep(nanoseconds: takes) }
            if let empties { try FakeReaderData.write([], to: empties) }
            if unanswered { throw ReaderWriteError.mayHaveRun("timed out") }
            return ReaderReply(status: 200, body: Data(#"{"status":"ok"}"#.utf8))
        }
    }

    /// Lists a conversation with a newest-turns object, and fails to read the whole one until it is mended; `held`, it does not answer for the whole
    /// one until then.
    private actor BrokenWhole: ReaderSource {
        let folder: FolderReaderSource
        private var broken = true
        private var held: Bool
        private var moved = false
        init(folder: URL, held: Bool = false) { self.folder = FolderReaderSource(folder: folder); self.held = held }
        func mend() { broken = false; held = false }
        func moveAndBreak() { moved = true; broken = true }
        func index() async throws -> LiveIndex {
            let i = try await folder.index()
            return LiveIndex(asOf: i.asOf, conversations: i.conversations.map { e in
                LiveIndex.Entry(id: e.id, ids: e.ids, object: e.object, stamp: moved ? e.stamp + "+" : e.stamp, pane: e.pane, turns: e.turns, newest: .init(object: "n/newest.json", stamp: "1", from: 0))
            })
        }
        func object(_ path: String) async throws -> Data {
            if path == "n/newest.json" { return try await folder.object("s/\(FakeReaderData.navigationSession).json") }
            while held { try await Task.sleep(nanoseconds: 10_000_000) }
            if broken { throw ReaderSourceError.status(500) }
            return try await folder.object(path)
        }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { [:] }
    }

    private func until(_ done: () -> Bool) async { let t = Date(); while !done() && Date().timeIntervalSince(t) < 30 { try? await Task.sleep(nanoseconds: 20_000_000) } }

    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("reader-header-\(UUID().uuidString)") }

    private func reopened(_ writer: ReaderWriter, in dir: URL? = nil, listing list: [FX.Conversation]? = nil) async throws -> ReaderModel {
        let dir = dir ?? folder()
        try FX.write(list ?? [FX.navigationConversation(), FX.headerReopenedConversation()], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.writer = writer
        m.show(session: FX.headerReopened)
        await until { m.phase == .ready && m.whole && m.session == FX.headerReopened }
        return m
    }

    @Test func closeWaitsForTheRebuildAndGoesOnToAnotherConversation() async throws {
        let writer = TimedWriter()
        let m = try await reopened(writer)
        await m.closeConversation()
        #expect(await writer.waits == [120])
        #expect(m.session == FX.navigationSession)
        #expect(m.originLine.isEmpty || m.originLine.contains("Main home"), "never the closed conversation's line")
    }

    @Test func closingTheOnlyConversationLeavesNoneOnScreen() async throws {
        let dir = folder()
        let m = try await reopened(TimedWriter(empties: dir), in: dir, listing: [FX.headerReopenedConversation()])
        await m.closeConversation()
        await until { m.phase == .missing }
        #expect(m.phase == .missing && m.conversations.isEmpty && m.title.isEmpty && !m.headerPillState.canClose)
    }

    @Test func syncReadsAgainAfterTheWholeConversationFailedToLoad() async throws {
        let dir = folder()
        try FX.write([FX.navigationConversation()], to: dir)
        let source = BrokenWhole(folder: dir)
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: FX.navigationSession)
        await until { m.wholeReadFailed }
        #expect(m.phase == .ready && !m.whole)
        #expect(m.header.failedSince != nil && m.syncLine == "Not synced yet")
        #expect(!m.loadingEarlier, "nothing is loading once the whole read has failed")
        #expect(m.earlierFailedLine == "Earlier turns could not be loaded. Sync tries again." && ReaderHeaderStatus.hasNote(m))
        await source.mend()
        await m.sync()
        #expect(m.earlierFailedLine == nil, "gone as soon as the turns are read again")
        await until { m.phase == .ready && m.whole }
        #expect(m.earlierFailedLine == nil && !ReaderHeaderStatus.hasNote(m))
        #expect(m.whole && m.turnCount == FX.navigationTurns)
        #expect(m.header.failedSince == nil && m.syncLine.hasPrefix("Synced "))
    }

    @Test func aMovedConversationThatCannotBeReadStaysFailedUntilItIsRead() async throws {
        let dir = folder()
        try FX.write([FX.navigationConversation()], to: dir)
        let source = BrokenWhole(folder: dir)
        await source.mend()
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: FX.navigationSession)
        await until { m.phase == .ready && m.whole }
        await source.moveAndBreak()
        await m.pollOnce()
        let since = try #require(m.header.failedSince)
        await m.pollOnce()
        #expect(m.header.failedSince == since, "the list reading fine does not start the eight seconds again")
        await source.mend()
        await m.pollOnce()
        #expect(m.header.failedSince == nil)
    }

    @Test func syncLeavesAnOpenThatIsStillRunningAlone() async throws {
        let dir = folder()
        try FX.write([FX.navigationConversation()], to: dir)
        let source = BrokenWhole(folder: dir, held: true)
        let m = ReaderModel(source: source, cacheDir: nil)
        m.newestCount = 3
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        let target = FX.uid(FX.navigationSession, 4)
        m.show(session: FX.navigationSession, message: target)
        await until { m.phase == .ready && !m.whole }
        #expect(m.loadingEarlier && ReaderHeaderStatus.hasNote(m))
        await m.sync()
        #expect(m.phase == .ready && !m.whole && m.controller.turnCount == 3, "the newest turns stay on screen")
        await source.mend()
        await until { m.phase == .ready && m.whole }
        m.controller.settle()
        #expect(abs((m.controller.turnTop(uid: target) ?? 9999) - 8) < 120, "the turn asked for is still gone to")
    }

    #if os(macOS)
    @Test func aShorterTextViewKeepsTheEndInViewAndLeavesAnEarlierPlaceAlone() async throws {
        let dir = folder()
        try FX.write([FX.navigationConversation()], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        let c = m.controller
        c.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        m.show(session: FX.navigationSession)
        await until { m.phase == .ready && m.whole }
        c.scrollToBottom()
        c.settle()
        c.container.frame = CGRect(x: 0, y: 0, width: 640, height: 500)
        #expect(c.viewportHeight <= 500 && c.isAtBottom)
        c.scrollToTurn(uid: FX.uid(FX.navigationSession, 4))
        c.settle()
        let place = c.scrollY
        c.container.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
        #expect(c.viewportHeight <= 400 && abs(c.scrollY - place) < 1)
    }
    #endif

    @Test func anUnansweredCloseSaysItMayStillBeClosing() async throws {
        let m = try await reopened(TimedWriter(unanswered: true))
        await m.closeConversation()
        #expect(m.jumpNotice == "worker-delta may still be closing: the reader has not answered.")
        #expect(m.session == FX.headerReopened)
    }

    @Test func theClosingLineStaysUntilTheCloseAnswers() async throws {
        let m = try await reopened(TimedWriter(takes: 1_000_000_000))
        m.noticeSeconds = 0.05
        let close = Task { await m.closeConversation() }
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(m.jumpNotice == "Closing worker-delta\u{2026}")
        await close.value
        #expect(m.jumpNotice == nil)
    }

    @Test func aFailedReadIsSaidOnlyAfterEightSeconds() {
        let m = ReaderModel(source: FolderReaderSource(folder: FileManager.default.temporaryDirectory), cacheDir: nil)
        let start = Date(timeIntervalSince1970: 1_796_462_047)
        m.noteSynced(start)
        m.noteSyncFailure("HTTP 500", start.addingTimeInterval(2))
        m.noteSyncFailure("HTTP 500", start.addingTimeInterval(8))
        #expect(!m.syncFailing && m.syncLine.hasPrefix("Synced "))
        m.noteSyncFailure("HTTP 500", start.addingTimeInterval(11))
        #expect(m.syncFailing && m.syncLine.hasPrefix("Not syncing since ") && m.syncLine.hasSuffix(": HTTP 500"))
        m.noteSynced(start.addingTimeInterval(13))
        #expect(!m.syncFailing && m.syncLine.hasPrefix("Synced "))
    }

    @Test func theOriginLineIsNeverTheConversationShownBefore() async throws {
        let m = try await reopened(TimedWriter())
        #expect(m.originLine.hasSuffix("session 00000000"))
        m.show(session: FX.navigationSession)
        #expect(m.originLine.isEmpty)
    }
}

/// The header's "Answer sheet" link names no sheet: it opens the conversation's newest.
@Suite("Native reader: the header's answer sheet", .serialized) @MainActor struct HeaderSheetTests {
    @Test func theNewestSheetOpens() async throws {
        let s = try await SheetEnv.make([SheetEnv.sheet(title: "First"), SheetEnv.sheet(at: SheetEnv.at + 600, title: "Second")], open: nil)
        s.model.openNewest()
        await s.model.opened()
        #expect(s.model.isOpen && s.model.current?.title == "Second")
    }
}
