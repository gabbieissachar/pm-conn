import Testing
import Foundation
@testable import ConnReader

/// What the column says when it has no conversation to draw (parity slice Q9): the rule's cases, and the model reaching them from folders.
@Suite("Native reader: the empty, loading and error words", .serialized) @MainActor struct NoticeWordsTests {
    func lines(_ phase: ReaderModel.Phase, indexRead: Bool = true, turns: Int = 3, whole: Bool = true) -> [String]? {
        ReaderNotice.of(phase: phase, indexRead: indexRead, turns: turns, whole: whole)?.lines
    }
    func folder(_ convs: [FakeReaderData.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-notice-\(UUID().uuidString)")
        try FakeReaderData.write(convs, to: dir)
        return dir
    }
    func model(_ dir: URL) -> ReaderModel { ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil) }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    @Test func eachStateSaysThePagesWords() {
        #expect(lines(.idle) == ["Pick an agent to read its conversation."])
        #expect(lines(.loading, indexRead: false) == ["Connecting to the local server\u{2026}"])
        #expect(lines(.loading) == ["Loading\u{2026}"])
        #expect(lines(.missing) == ["No transcript yet for this session.", "It opens here as soon as there is one."])
        #expect(lines(.ready, turns: 0) == ["No turns in this session."])
        #expect(lines(.ready, turns: 0, whole: false) == nil)
        #expect(lines(.ready) == nil)
        #expect(NoticeWords.pickerEmpty == "No conversation on the reader")
    }

    @Test func onlyLoadingSpinsAndOnlyAFailureOffersAgain() throws {
        let loading = try #require(ReaderNotice.of(phase: .loading, indexRead: true, turns: 0, whole: true))
        #expect(loading.spinner && !loading.retry)
        let failed = try #require(ReaderNotice.of(phase: .failed("why"), indexRead: true, turns: 0, whole: true))
        #expect(failed.lines == ["why"] && failed.retry && !failed.spinner)
    }

    @Test func theModelSaysConnectingOnlyUntilTheListIsFirstRead() async throws {
        let dir = try folder([.init(id: "one", pane: "One", exchanges: FakeReaderData.exchanges(id: "one", turns: 3, seed: 2)),
                              .init(id: "two", pane: "Two", exchanges: FakeReaderData.exchanges(id: "two", turns: 3, seed: 3))])
        let m = model(dir)
        #expect(m.notice?.lines == [NoticeWords.idle])
        m.show(session: "one")
        #expect(m.notice?.lines == [NoticeWords.connecting])
        try await until { m.phase == .ready && m.whole }
        #expect(m.notice == nil)
        m.show(session: "two")
        #expect(m.notice?.lines == [NoticeWords.loading])
    }

    @Test func aConversationWithNoTurnsSaysSoUntilOneComes() async throws {
        let dir = try folder([.init(id: "none", pane: "None", exchanges: [])])
        let m = model(dir)
        m.show(session: "none")
        try await until { m.phase == .ready }
        #expect(m.notice?.lines == [NoticeWords.noTurns])
        try FakeReaderData.write([.init(id: "none", pane: "None", exchanges: FakeReaderData.exchanges(id: "none", turns: 1, seed: 2))], to: dir)
        await m.pollOnce()
        #expect(m.turnCount == 1 && m.notice == nil)
    }

    @Test func aSessionNotListedSaysTheSameWhenNothingIsListed() async throws {
        let listed = model(try folder([.init(id: "one", pane: "One", exchanges: FakeReaderData.exchanges(id: "one", turns: 1, seed: 2))]))
        listed.show(session: "other")
        try await until { listed.phase == .missing }
        #expect(listed.notice?.lines.first == NoticeWords.noTranscript)
        let empty = model(try folder([]))
        empty.show(session: "other")
        try await until { empty.phase == .missing }
        #expect(empty.notice?.lines.first == NoticeWords.noTranscript)
    }

    @Test func thePickerSaysNothingIsListedOnlyOnceTheListWasRead() async throws {
        let m = model(try folder([]))
        #expect(m.pickerEmptyLine == NoticeWords.idle)
        m.show(session: "other")
        #expect(m.pickerEmptyLine == NoticeWords.connecting)
        try await until { m.phase == .missing }
        #expect(m.pickerEmptyLine == NoticeWords.pickerEmpty)
        let gone = model(FileManager.default.temporaryDirectory.appendingPathComponent("reader-notice-gone-\(UUID().uuidString)"))
        gone.show(session: "one")
        try await until { gone.phase != .loading }
        #expect(gone.pickerEmptyLine.hasPrefix("Could not load the transcripts: "))
    }

    @Test func aFileThatCannotBeReadSaysWhichAsThePageDoes() async throws {
        let gone = model(FileManager.default.temporaryDirectory.appendingPathComponent("reader-notice-gone-\(UUID().uuidString)"))
        gone.show(session: "one")
        try await until { gone.phase != .loading }
        #expect(gone.notice?.lines.first?.hasPrefix("Could not load the transcripts: ") == true && gone.notice?.retry == true)
        let dir = try folder([.init(id: "one", pane: "One", exchanges: FakeReaderData.exchanges(id: "one", turns: 1, seed: 2))])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("s/one.json"))
        let m = model(dir)
        m.show(session: "one")
        try await until { m.phase != .loading }
        #expect(m.notice?.lines.first?.hasPrefix("Could not load this: ") == true && m.notice?.retry == true)
    }
}
