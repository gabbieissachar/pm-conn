import Testing
import Foundation
@testable import ConnReader

/// The step sheet in the model: a click on a step row opens it, the outputs are asked for once, Prev and Next, Format and Copy, the "show all"
/// buttons, a failed ask that is asked again, and a source that counts what it is asked.
@Suite("Native reader: the step sheet's flow", .serialized) @MainActor struct StepSheetModelTests {
    static let chrome = FakeReaderData.chromeSession
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func uid(_ n: Int) -> String { FakeReaderData.uid(Self.chrome, n) }

    /// Counts the output asks and can fail the first ones.
    final class CountingSource: ReaderSource, @unchecked Sendable {
        let inner: FolderReaderSource
        private let lock = NSLock()
        private var _asks = 0, _failFirst: Int
        init(inner: FolderReaderSource, failFirst: Int = 0) { self.inner = inner; _failFirst = failFirst }
        var asks: Int { lock.withLock { _asks } }
        func index() async throws -> LiveIndex { try await inner.index() }
        func object(_ path: String) async throws -> Data { try await inner.object(path) }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] {
            let fail: Bool = lock.withLock { _asks += 1; if _failFirst > 0 { _failFirst -= 1; return true }; return false }
            if fail { throw ReaderSourceError.status(500) }
            try? await Task.sleep(nanoseconds: 30_000_000)
            return try await inner.stepOutputs(conversation: id, machine: machine)
        }
    }

    func open(failFirst: Int = 0) async throws -> (ReaderModel, CountingSource) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-sheet-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: Self.chrome, pane: "Chrome", exchanges: FakeReaderData.chromeExchanges(id: Self.chrome), outputs: FakeReaderData.chromeOutputs(id: Self.chrome))], to: dir)
        let src = CountingSource(inner: FolderReaderSource(folder: dir), failFirst: failFirst)
        let m = ReaderModel(source: src, cacheDir: nil)
        m.show(session: Self.chrome)
        try await until { m.phase == .ready && m.whole }
        return (m, src)
    }
    func turnIndex(_ m: ReaderModel, _ n: Int) -> Int { m.controller.uids.firstIndex(of: uid(n))! }

    @Test func aClickOnAStepRowOpensItsSheetAndTheOutputIsAskedForOnce() async throws {
        let (m, src) = try await open()
        m.toggle("run:0", atTurn: turnIndex(m, 9))
        let c = m.controller
        // The row is a link of the reader's own, and a click on it ends where a click on the text ends.
        let link = ReaderAction.step(0).link
        let at = try #require(c.offset(ofLink: link, inTurn: uid(9)))
        #expect(c.activate(link: link, atOffset: at))
        #expect(m.sheet == .init(uid: uid(9), index: 0))
        #expect(m.sheetContent?.kind == "Ran" && m.sheetContent?.command?.original == "cd /r && grep -rn column Sources/ | head -20; echo done")
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        guard case .code(let text, _)? = m.sheetContent?.output.first else { Issue.record("no output"); return }
        #expect(text.hasPrefix("match 29") && text.hasSuffix("match 40"))
        #expect(m.sheetContent?.output.contains(.showAll(total: 40)) == true)
        #expect(src.asks == 1)
        // Another step with output: no second ask.
        m.moveStep(by: 1)
        #expect(m.sheet?.index == 1 && m.sheetContent?.output.isEmpty == false)
        #expect(src.asks == 1, "the outputs of the conversation are in hand")
    }

    @Test func prevAndNextStopAtTheEndsAndTheShowAllButtonsAreForThatStepOnly() async throws {
        let (m, _) = try await open()
        m.toggle("run:0", atTurn: turnIndex(m, 9))
        m.openStep(0, atTurn: turnIndex(m, 9))
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        m.moveStep(by: -1)
        #expect(m.sheet?.index == 0, "no step before the first")
        m.showAllOutput()
        #expect(m.sheet?.allOutput == true)
        guard case .code(let all, _)? = m.sheetContent?.output.first else { Issue.record("no output"); return }
        #expect(all.hasPrefix("match 1\n") && all.contains("match 40") && !(m.sheetContent?.output.contains(.showAll(total: 40)) ?? true))
        m.moveStep(by: 1)
        #expect(m.sheet?.allOutput == false && m.sheet?.allDiff == false, "a new step starts with its own buttons")
        m.openStep(11, atTurn: turnIndex(m, 9))
        m.moveStep(by: 1)
        #expect(m.sheet?.index == 11 && m.sheetContent?.canNext == false)
        m.openStep(7, atTurn: turnIndex(m, 9))
        #expect(m.sheetContent?.diff?.rows.count == 12 && (m.sheetContent?.diff?.hidden ?? 0) > 0)
        m.showAllDiff()
        #expect(m.sheetContent?.diff?.hidden == 0 && m.sheetContent?.diff?.rows.count == 20)
        m.closeStep()
        #expect(m.sheet == nil && m.sheetContent == nil)
    }

    @Test func formatLaysTheCommandOutAndCopyKeepsTheOriginal() async throws {
        let (m, _) = try await open()
        var copied: [String] = []
        m.controller.onCopyCode = { copied.append($0) }
        m.openStep(0, atTurn: turnIndex(m, 9))
        let original = "cd /r && grep -rn column Sources/ | head -20; echo done"
        #expect(m.sheetContent?.command?.canFormat == true && m.sheetContent?.command?.shown == original)
        m.toggleFormat()
        #expect(m.sheetContent?.command?.shown == "cd /r &&\n  grep -rn column Sources/ |\n  head -20\necho done" && m.stepFormat)
        m.copyStepCommand()
        #expect(copied == [original], "Copy copies the command as it was")
        m.toggleFormat()
        #expect(m.sheetContent?.command?.shown == original)
        m.openStep(4, atTurn: turnIndex(m, 9))
        #expect(m.sheetContent?.command?.canFormat == false)
    }

    @Test func aFailedStepShowsItsKeptTailAtOnceThenTheFullOutputWithItsSizeNote() async throws {
        let (m, _) = try await open()
        m.openStep(3, atTurn: turnIndex(m, 9))
        #expect(m.sheetContent?.failed == true)
        let early = m.sheetContent?.output ?? []
        #expect(early.first == .code("FAILED test_mirror: expected 3 tables, got 2", failed: true))
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        let full = m.sheetContent?.output ?? []
        guard case .code(let text, let failed)? = full.first else { Issue.record("no output"); return }
        #expect(failed && text.hasSuffix("got 2") && text.contains("test output line 80"))
        #expect(full.contains { if case .note(let n) = $0 { return n.hasPrefix("The copy keeps the last") && n.hasSuffix("of 9,000 characters.") } else { return false } })
    }

    @Test func aKeptStepAndAStepWithNoOutputNeverAskAndAMissingOneSaysSo() async throws {
        let (m, src) = try await open()
        m.openStep(2, atTurn: turnIndex(m, 9))
        #expect(m.sheetContent?.output == [.note("Not kept: this touched a dotfile or a credential path.")])
        m.openStep(4, atTurn: turnIndex(m, 9))
        #expect(m.sheetContent?.output.isEmpty == true)
        m.openStep(8, atTurn: turnIndex(m, 9))
        #expect(m.sheetContent?.output == [.note("120 lines read. The text of a file the agent read is never kept.")])
        #expect(src.asks == 0, "nothing was asked for")
        m.openStep(5, atTurn: turnIndex(m, 9))
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        #expect(m.sheetContent?.output == [.note("No output was kept for this step.")])
        #expect(src.asks == 1)
    }

    @Test func aFailedAskIsSaidAndAskedAgainByTryAgainAndByTheNextSheet() async throws {
        let (m, src) = try await open(failFirst: 2)
        m.openStep(0, atTurn: turnIndex(m, 9))
        try await until { if case .failed = m.stepOutputs { return true }; return false }
        #expect(m.sheetContent?.output == [.note("Could not load the output: HTTP 500"), .retry])
        m.retryOutputs()
        #expect(m.sheetContent?.output == [.note("Could not load the output: HTTP 500"), .downloading])
        m.retryOutputs()  // the button is off while it downloads: a second press asks for nothing
        try await until { if case .failed = m.stepOutputs { return true }; return false }
        #expect(src.asks == 2)
        // The next sheet asks again (a failed ask is not remembered), and this time it answers.
        m.closeStep()
        m.openStep(0, atTurn: turnIndex(m, 9))
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        #expect(src.asks == 3 && m.sheetContent?.output.contains(.showAll(total: 40)) == true)
    }

    @Test func switchingConversationClosesTheSheetAndDropsTheOutputs() async throws {
        let (m, _) = try await open()
        m.openStep(0, atTurn: turnIndex(m, 9))
        try await until { if case .ready = m.stepOutputs { return true }; return false }
        m.show(session: "elsewhere-that-is-not-listed")
        #expect(m.sheet == nil && m.stepOutputs == .idle)
    }

    @Test func aStepLinkNobodyMadeOpensNothing() async throws {
        let (m, _) = try await open()
        #expect(m.controller.activate(link: "conn-reader:step?i=999", atOffset: 0), "the controller takes it")
        #expect(m.sheet == nil, "a step that is not in the turn opens no sheet")
        m.openStep(0, atTurn: 9999)
        m.openStep(-1, atTurn: 0)
        #expect(m.sheet == nil)
    }
}
