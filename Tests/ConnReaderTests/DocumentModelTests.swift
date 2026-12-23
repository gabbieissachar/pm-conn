import Testing
import Foundation
@testable import ConnReader

/// Slice D5 through the model: the list a conversation's files make, a click on a chip opening the view, a live update, a switch of conversation.
@Suite("Native reader: the files in the model", .serialized) @MainActor struct DocumentModelTests {
    static let session = FakeReaderData.filesSession
    static let folder = FakeReaderData.filesFolder
    typealias ID = FakeReaderData.FileID

    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func write(_ extra: [[String: Any]] = [], documents: [String: [String: Any]]? = nil, to dir: URL? = nil) throws -> URL {
        let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("reader-files-\(UUID().uuidString)")
        let base = FakeReaderData.filesConversation()
        let docs = documents ?? FakeReaderData.filesDocuments(folder: Self.folder)
        try FakeReaderData.write([.init(id: Self.session, pane: "Files", exchanges: base.exchanges + extra, objectFields: ["documents": docs]),
                                  .init(id: "other-d5", pane: "Other", exchanges: FakeReaderData.exchanges(id: "other-d5", turns: 2, seed: 4))], to: dir)
        return dir
    }
    func ready(_ dir: URL) async throws -> ReaderModel {
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.show(session: Self.session)
        try await until { m.phase == .ready && m.whole }
        return m
    }
    func uid(_ n: Int) -> String { FakeReaderData.uid(Self.session, n) }
    /// A click on a chip the way the text view makes it: the link, at the character where the turn's text carries it.
    @discardableResult func click(_ m: ReaderModel, _ id: String, turn n: Int) -> Bool {
        let link = ReaderAction.turn("doc", id).link
        guard let at = m.controller.offset(ofLink: link, inTurn: uid(n)) else { return false }
        return m.controller.activate(link: link, atOffset: at)
    }

    @Test func theListHoldsTheFilesTheTurnsNameOldestNamedFirstAndEachOnce() async throws {
        let m = try await ready(try write())
        // Turn by turn: the message's files, then the reply's; a file named again moves to its newest place; a missing record is not listed.
        let want = [ID.numbers, ID.page, ID.shot, ID.spaces, ID.gone, ID.note, ID.odd, ID.unnamed] + (1...FakeReaderData.filesMany).map { ID.part($0) } + [ID.plan, ID.other]
        #expect(m.listedDocuments.map(\.id) == want, "\(m.listedDocuments.map(\.id))")
        let plan = try #require(m.listedDocuments.first { $0.id == ID.plan })
        #expect(plan.at == 1_796_000_000 + 5 * 600 + 60, "the time of the turn that last named it")
        let spaces = try #require(m.listedDocuments.first { $0.id == ID.spaces })
        #expect(spaces.at == 1_796_001_200, "a message's file takes the message's time: \(spaces.at)")
        #expect(m.controller.turnText(uid(0)).contains("Files\t"), "the chips are in the text")
    }

    @Test func aClickOnAChipOpensItsFileInTheViewAndAPageGoesOutside() async throws {
        let m = try await ready(try write())
        var editor: [String] = []
        var system: [(String, DocKind)] = []
        m.onOpenFile = { editor.append($0) }
        m.onOpenExternal = { system.append(($0, $1)) }
        // The reply's chips (turns 0, 1 and 3) and the message's (turn 2, which names two files in its message and none in its reply).
        for (id, n) in [(ID.plan, 0), (ID.numbers, 0), (ID.shot, 1), (ID.spaces, 2), (ID.plan, 2), (ID.gone, 3), (ID.unnamed, 3), (ID.page, 1)] {
            #expect(click(m, id, turn: n) && m.documentsOpen && m.currentDocument?.id == id && m.turnBehind == uid(n), "\(id)")
            m.closeDocuments()
        }
        #expect(m.controller.linkCount(prefix: "conn-reader:turn?a=doc", inTurn: uid(2)) == 2, "the message names two files")
        #expect(editor.isEmpty && system.map(\.0) == ["\(Self.folder)/site/index.html"] && system.map(\.1) == [.html], "\(editor) \(system.map(\.0))")
    }

    @Test func aMissingIdOrASourceThatServesNoFilesOpensNothing() async throws {
        let dir = try write()
        let m = try await ready(dir)
        // A link for an id the list does not hold is the reader's own link and does nothing.
        #expect(m.controller.activate(link: ReaderAction.turn("doc", "nothere").link, atOffset: m.controller.turnStart(uid(0)) ?? 0) && !m.documentsOpen)
        let bare = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        bare.show(session: Self.session)
        try await until { bare.phase == .ready && bare.whole }
        #expect(!bare.canOpen(tab: .documents))
        click(bare, ID.plan, turn: 0)
        #expect(!bare.documentsOpen)
    }

    @Test func aLiveUpdateThatNamesAFileAddsItToTheList() async throws {
        let dir = try write()
        let m = try await ready(dir)
        let before = m.listedDocuments.count
        // The reader's next build: a new turn names a file the object now lists.
        var docs = FakeReaderData.filesDocuments(folder: Self.folder)
        docs["d5late0099"] = ["id": "d5late0099", "name": "late.md", "path": "\(Self.folder)/late/late.md", "dir": "\(Self.folder)/late", "mention": "late.md", "mtime": 1_796_100_000.0, "lazy": true]
        var late = FakeReaderData.exchange(Self.session, 6, at: 1_796_100_000, reply: "Also late.md.", input: "One more.", steps: 0)
        late["documents"] = ["d5late0099"]; late["verdict"] = "no-action"
        _ = try write([late], documents: docs, to: dir)
        await m.pollOnce()
        try await until { m.turnCount == 7 }
        #expect(m.listedDocuments.count == before + 1 && m.listedDocuments.last?.id == "d5late0099", "\(m.listedDocuments.count)")
        #expect(m.controller.turnText(uid(6)).contains("late.md"))
    }

    @Test func switchingToAnotherConversationClearsTheListAndClosesTheView() async throws {
        let m = try await ready(try write())
        #expect(!m.documentsOpen && !m.listedDocuments.isEmpty)
        m.open(tab: .documents)
        #expect(m.documentsOpen)
        m.show(session: "other-d5")
        try await until { m.session == "other-d5" && m.phase == .ready }
        #expect(m.listedDocuments.isEmpty && !m.documentsOpen, "another conversation's files are not these")
        m.show(session: nil)
        #expect(m.listedDocuments.isEmpty && !m.documentsOpen)
    }

    @Test func aFileTheAppDoesNotOpenIsListedAndHasNoChip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-files-none-\(UUID().uuidString)")
        var e = FakeReaderData.exchange("x-d5", 0, at: 1_796_000_000, reply: "A note.", input: "Hi", steps: 0)
        e["documents"] = ["n1"]
        try FakeReaderData.write([.init(id: "x-d5", pane: "None", exchanges: [e], objectFields: ["documents": ["n1": ["id": "n1", "name": "archive.bin", "path": "/w/archive.bin", "dir": "/w", "kind": "note"]]])], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.show(session: "x-d5")
        try await until { m.phase == .ready && m.whole }
        #expect(m.listedDocuments.map(\.id) == ["n1"] && !m.controller.turnText(FakeReaderData.uid("x-d5", 0)).contains("Files"))
    }

    @Test func openingTheViewTakesAStepSheetAwayAndTheTabWaitsForTheWholeConversation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-files-step-\(UUID().uuidString)")
        // Twenty turns with steps, the last two naming a file, and a small first paint so the rest is built after it.
        var exchanges = FakeReaderData.exchanges(id: "s-d5", turns: 20, seed: 5)
        for i in 0..<20 where (exchanges[i]["steps"] as? [Any])?.isEmpty != false { exchanges[i]["steps"] = [FakeReaderData.step("ran", turn: i, index: 0, notesBefore: 0)]; exchanges[i]["tools"] = 1 }
        for i in 18..<20 { exchanges[i]["documents"] = ["p1"] }
        try FakeReaderData.write([.init(id: "s-d5", pane: "Steps", exchanges: exchanges, objectFields: ["documents": ["p1": ["id": "p1", "name": "plan.md", "path": "/w/plan.md", "dir": "/w", "lazy": true]]])], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.newestCount = 3
        var midBuild: [Bool] = []
        m.afterBuild = { midBuild.append(m.canOpen(tab: .documents)) }
        m.show(session: "s-d5")
        try await until { m.phase == .ready && m.whole }
        #expect(midBuild == [false], "while only the newest turns are painted the header's tab waits: \(midBuild)")
        #expect(m.canOpen(tab: .documents) && m.listedDocuments.count == 1)
        m.openStep(0, atTurn: 0)
        #expect(m.sheet != nil)
        m.open(tab: .documents)
        #expect(m.documentsOpen && m.sheet == nil, "the view and the step sheet are never open together")
    }
}
