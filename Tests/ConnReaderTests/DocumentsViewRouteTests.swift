import Testing
import Foundation
@testable import ConnReader

/// Slice Q10 through the reader's own text: what a chip does before the whole conversation is in, and what nothing in a shown file can do.
@Suite("Native reader: the Documents view from the text", .serialized) @MainActor struct DocumentsViewRouteTests {
    func until(_ timeout: Double = readerTestPatience, _ done: () -> Bool) async { let t = Date(); while !done() && Date().timeIntervalSince(t) < timeout { try? await Task.sleep(nanoseconds: 20_000_000) } }

    /// The made-up source whose whole conversation cannot be read, so only the newest turns are ever painted.
    struct NewestOnly: ReaderSource, ReaderDocumentSource {
        let base: FixtureDocumentSource
        func index() async throws -> LiveIndex { try await base.index() }
        func object(_ path: String) async throws -> Data {
            if path.hasPrefix("s/") { throw ReaderSourceError.badPath(path) }
            return try await base.object(path)
        }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await base.stepOutputs(conversation: id, machine: machine) }
        func read(_ request: DocumentRequest) async throws -> Data { try await base.read(request) }
        func served(_ address: FileAddress) async throws -> Data { try await base.served(address) }
    }

    @Test func aChipOfTheNewestTurnsOpensItsFileWhileTheRestIsNotIn() async throws {
        let id = "long-q10"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-docs-long-\(UUID().uuidString)")
        // Long enough for the reader's build to write a newest object, with the turns that name files at the end.
        let before = (100..<140).map { FakeReaderData.exchange(id, $0, at: 1_795_000_000 + Double($0), reply: String(repeating: "made up words ", count: 1500), input: "more", steps: 0) }
        try FakeReaderData.write([.init(id: id, pane: "Long", exchanges: before + FakeReaderData.filesExchanges(id: id),
                                        objectFields: ["documents": FakeReaderData.filesDocuments(folder: FixtureDocuments.root)])], to: dir)
        let m = ReaderModel(source: NewestOnly(base: FixtureDocumentSource(FolderReaderSource(folder: dir), documents: FixtureDocuments())), cacheDir: nil)
        m.show(session: id)
        await until { m.phase == .ready }
        #expect(!m.whole)
        let link = ReaderAction.turn(ReaderAction.documentAction, FakeReaderData.FileID.plan).link, turn = FakeReaderData.uid(id, 0)
        let at = try #require(m.controller.offset(ofLink: link, inTurn: turn))
        #expect(m.controller.activate(link: link, atOffset: at))
        #expect(m.documentsOpen && m.currentDocument?.id == FakeReaderData.FileID.plan && m.turnBehind == turn)
    }

    @Test func nothingInAShownFileOpensAFileOfThisMac() {
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: FileManager.default.temporaryDirectory), documents: FixtureDocuments()), cacheDir: nil)
        m.onOpenFile = { _ in }
        let conversationOpens = m.controller.onOpenFile != nil, shownFileOpens = m.documentController.onOpenFile != nil
        #expect(conversationOpens && !shownFileOpens)
    }
}
