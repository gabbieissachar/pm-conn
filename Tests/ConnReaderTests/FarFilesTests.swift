import Testing
import Foundation
@testable import ConnReader

/// Another machine's files (multi-machine slice X2): listed and read in the Documents view, never opened as a file of this Mac. Made-up files from
/// a stand-in: nothing is read from disk but the test's own made-up index.
@Suite("Native reader: files of other machines", .serialized) @MainActor struct FarFilesTests {
    typealias FX = FakeReaderData
    nonisolated static let localID = "00000000-0000-4000-8000-00000000fa0a"

    static var local: FX.Conversation {
        .init(id: localID, pane: "here-review", exchanges: FX.farExchanges(id: localID), entryFields: ["pane": ["label": "here-review", "live": true]])
    }

    /// The reader's document requests, keeping each one.
    final class Asked: ReaderSource, ReaderDocumentSource, @unchecked Sendable {
        let inner: FixtureDocumentSource
        private let lock = NSLock()
        private var _requests: [DocumentRequest] = []
        init(_ inner: FixtureDocumentSource) { self.inner = inner }
        var requests: [DocumentRequest] { lock.withLock { _requests } }
        func index() async throws -> LiveIndex { try await inner.index() }
        func object(_ path: String) async throws -> Data { try await inner.object(path) }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await inner.stepOutputs(conversation: id, machine: machine) }
        func read(_ request: DocumentRequest) async throws -> Data { lock.withLock { _requests.append(request) }; return try await inner.read(request) }
        func served(_ address: FileAddress) async throws -> Data { try await inner.served(address) }
    }

    /// What left the reader: paths handed to the Editor and files handed to the system.
    final class Doors { var editor: [String] = []; var system: [String] = [] }

    func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("far-files-\(UUID().uuidString)")
        try FX.write([Self.local] + FX.farConversations(), to: dir, machines: FX.fixtureMachines())
        return dir
    }

    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    func rig(_ session: String = FX.farSession) async throws -> (model: ReaderModel, asked: Asked, doors: Doors) {
        let asked = Asked(FixtureDocumentSource(FolderReaderSource(folder: try folder()))), doors = Doors()
        let m = ReaderModel(source: asked, cacheDir: nil)
        m.onOpenFile = { doors.editor.append($0) }
        m.onOpenExternal = { path, _ in doors.system.append(path) }
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: session)
        try await until { m.phase == .ready && m.whole && m.session == session }
        m.controller.settle()
        return (m, asked, doors)
    }

    /// The paths a built turn links.
    func linked(_ t: TurnText) -> [String] {
        t.links.compactMap { link in if case .file(let path)? = URL(string: link).flatMap(ReaderAction.init) { return path }; return nil }
    }

    // MARK: The object

    func object(_ machine: String?) throws -> LiveConversation {
        func rec(_ id: String) -> [String: Any] { ["id": id, "name": "plan.md", "path": "/example/notes/plan.md"] }
        let ids = ["own": "lab-1.aaaaaaaaaa", "other": "lab-2.bbbbbbbbbb", "bare": "cccccccccc", "forged": "lab-1.not-a-file-id"]
        let exchange: [String: Any] = ["uid": "u1", "input": "Read it.", "reply": "Done.", "documents": ["own", "other", "bare", "forged"], "input_documents": ["bare", "own"],
                                       "typed": ["cards": 1], "sheet": "Q1: yes or no?", "sheet_cards": [["key": "Q1", "q": "yes or no?", "rec": "yes"]], "sheet_count": 2]
        let data = try JSONSerialization.data(withJSONObject: ["id": "c", "exchanges": [exchange], "documents": ids.mapValues(rec)])
        return try LiveConversation.decode(data, machine: machine)
    }

    @Test func aFarObjectKeepsOnlyItsOwnMachinesFilesAndItsSheet() throws {
        let far = try #require(try object("lab-1").turns.first)
        #expect(far.documents.map(\.id) == ["lab-1.aaaaaaaaaa"] && far.inputDocuments.map(\.id) == ["lab-1.aaaaaaaaaa"], "\(far.documents.map(\.id))")
        #expect(far.machine == "lab-1" && !far.sheet.isEmpty && far.sheetCards.count == 1 && far.sheetCount == 2 && far.typedAsk)
        // This Mac's own is read as it was.
        let here = try #require(try object(nil).turns.first)
        #expect(here.documents.count == 4 && here.inputDocuments.count == 2 && !here.sheet.isEmpty && here.sheetCards.count == 1 && here.sheetCount == 2 && here.typedAsk)
    }

    // MARK: The links

    @Test func aFarTurnLinksOnlyTheFilesItListsAndNoPage() throws {
        func doc(_ id: String, _ path: String, kind: String = "") -> DocumentRef { DocumentRef(id: id, name: String(path.split(separator: "/").last ?? ""), path: path, kind: kind) }
        let listed = doc(FX.FarFileID.plan, FX.farPath), page = doc(FX.FarFileID.page, FX.farPagePath, kind: "html")
        let foreign = doc("lab-2.dddddddddd", "/example/notes/other.md")
        func turn(_ documents: [DocumentRef], machine: String?) -> Turn {
            var t = Turn(uid: "u1", at: 1, message: "See `\(FX.farPath)`.", reply: "Read \(FX.farPath), \(FX.farPagePath), /example/notes/other.md and /example/here/own.md. `/example/here/own.md`",
                         replyAt: 2, documents: documents)
            t.machine = machine
            return t
        }
        let all = [listed, page, foreign]
        #expect(Set(linked(TurnTextMaker.make(turn(all, machine: FX.farUpMachine)))) == [FX.farPath])
        #expect(Set(linked(TurnTextMaker.make(turn(all, machine: nil)))) == [FX.farPath, FX.farPagePath, "/example/notes/other.md", "/example/here/own.md"])
        // The listed files are chips too: on the iPhone, which draws no path link, they are the way to a far file.
        let drawn = TurnTextMaker.make(turn([listed], machine: FX.farUpMachine))
        #expect(drawn.links.contains { if case .turn("doc", let v)? = URL(string: $0).flatMap(ReaderAction.init) { return v == listed.id }; return false }, "\(drawn.links)")
        // A turn that lists nothing links nothing, whatever it names.
        #expect(linked(TurnTextMaker.make(turn([], machine: FX.farUpMachine))).isEmpty)
    }

    // MARK: Opening

    @Test func noFarFileLeavesTheReader() async throws {
        let (m, asked, doors) = try await rig()
        #expect(m.listedDocuments.map(\.id).contains(FX.FarFileID.plan) && m.listedDocuments.allSatisfy { DocBrowse.machine(ofID: $0.id) == FX.farUpMachine })
        // A click on the path in the text opens the view.
        let link = ReaderAction.file(FX.farPath).link
        let at = try #require(m.controller.offset(ofLink: link, inTurn: FX.uid(FX.farSession, 0)))
        #expect(m.controller.activate(link: link, atOffset: at))
        try await until { m.documentsView.isOpen && m.currentDocument?.id == FX.FarFileID.plan }
        try await until { asked.requests.contains(.markdown(id: FX.FarFileID.plan)) }
        // Its line says whose it is: the header shows no machine in this view.
        let shown = try #require(m.currentDocument?.doc)
        #expect(m.documentLine(shown, "plan.md") == "lab-1 \u{00B7} plan.md" && m.documentLine(DocumentRef(id: "aaaaaaaaaa"), "plan.md") == "plan.md")
        // A path the conversation does not list opens nothing.
        m.openPath(inText: "/example/here/own.md")
        #expect(m.currentDocument?.id == FX.FarFileID.plan)
        for id in [FX.FarFileID.plan, FX.FarFileID.data, FX.FarFileID.page, FX.FarFileID.shot] {
            m.showDocument(id)
            let file = try #require(m.currentDocument?.doc)
            #expect(file.id == id && !m.isLocal(file) && !m.canOpenInEditor(file) && !m.canOpenAlone(file), "\(id)")
            m.openInEditor()
            m.openAlone()
        }
        // Its text and its picture are asked for by the id that carries the machine.
        try await until { asked.requests.contains(.sourceText(id: FX.FarFileID.data)) && asked.requests.contains(.picture(id: FX.FarFileID.shot)) }
        #expect(doors.editor.isEmpty && doors.system.isEmpty, "\(doors.editor) \(doors.system)")
    }

    @Test func aPathClickedWhileNoConversationIsSetOpensNothing() async throws {
        let (m, _, doors) = try await rig()
        // The far conversation's text is still held here, and nothing says whose it is.
        m.show(session: Self.localID)
        m.openPath(inText: FX.farPath)
        #expect(doors.editor.isEmpty && doors.system.isEmpty, "\(doors.editor)")
    }

    @Test func aPathInThisMacsConversationStillGoesToTheEditor() async throws {
        let (m, _, doors) = try await rig(Self.localID)
        m.openPath(inText: FX.farPath)
        #expect(doors.editor == [FX.farPath])
    }

    @Test func aFileOpenedFromAFolderStaysWithItsMachinesConversation() async throws {
        let source = MachinesDisplayTests.AwaySource(FolderReaderSource(folder: try folder()))
        let files = FixtureDocumentSource(source)
        let m = ReaderModel(source: files, cacheDir: nil)
        m.show(session: FX.farSession)
        try await until { m.phase == .ready && m.whole }
        m.openFolderFile(FixtureDocuments.code)
        try await until { m.listedDocuments.contains { $0.doc.path == FixtureDocuments.code } }
        #expect(m.documentWork.opened.keys.sorted() == ["\(FX.farUpMachine):\(FX.farSession)"])
    }
}
