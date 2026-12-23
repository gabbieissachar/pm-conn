import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Slice Q10 through the model: the Documents view's list and the file on screen, Files > Folder with its search and pins, and what closes the view.
@Suite("Native reader: the Documents view in the model", .serialized) @MainActor struct DocumentsViewModelTests {
    static let session = FakeReaderData.filesSession
    static let root = FixtureDocuments.root
    typealias ID = FakeReaderData.FileID

    func until(_ timeout: Double = readerTestPatience, _ done: () -> Bool) async { let t = Date(); while !done() && Date().timeIntervalSince(t) < timeout { try? await Task.sleep(nanoseconds: 20_000_000) } }

    /// Lets a test hold an answer back until it says so.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var released = false
        var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return released }
        func release() { lock.lock(); released = true; lock.unlock() }
        func wait() async { while !isOpen { try? await Task.sleep(nanoseconds: 10_000_000) } }
    }

    /// The made-up source, but the answer to "open this file" waits at the gate.
    struct SlowOpen: ReaderSource, ReaderDocumentSource {
        let base: FixtureDocumentSource
        let gate: Gate
        func index() async throws -> LiveIndex { try await base.index() }
        func object(_ path: String) async throws -> Data { try await base.object(path) }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await base.stepOutputs(conversation: id, machine: machine) }
        func read(_ request: DocumentRequest) async throws -> Data {
            if case .openFile = request { await gate.wait() }
            return try await base.read(request)
        }
        func served(_ address: FileAddress) async throws -> Data { try await base.served(address) }
    }

    /// The made-up source as a reader that keeps what was chosen in a folder in memory: until a file is chosen, and again after `forget`, its picture is
    /// "not on the page".
    final class Forgetful: ReaderSource, ReaderDocumentSource, @unchecked Sendable {
        private let lock = NSLock()
        private var known = false
        let base: FixtureDocumentSource
        init(_ base: FixtureDocumentSource) { self.base = base }
        private var isKnown: Bool { lock.lock(); defer { lock.unlock() }; return known }
        private func keep(_ value: Bool) { lock.lock(); known = value; lock.unlock() }
        func forget() { keep(false) }
        func index() async throws -> LiveIndex { try await base.index() }
        func object(_ path: String) async throws -> Data { try await base.object(path) }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await base.stepOutputs(conversation: id, machine: machine) }
        func read(_ request: DocumentRequest) async throws -> Data {
            if case .openFile = request { keep(true) }
            if case .picture = request, !isKnown { return Data(#"{"status":"error","code":"not_listed","message":"That file is not on the page. Sync to rebuild it."}"#.utf8) }
            return try await base.read(request)
        }
        func served(_ address: FileAddress) async throws -> Data { try await base.served(address) }
    }

    /// The files conversation, read from a folder of made-up data by a source that serves its files too.
    func ready(_ files: FixtureDocuments = FixtureDocuments(), slow gate: Gate? = nil) async throws -> ReaderModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-docs-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: Self.session, pane: "Files", exchanges: FakeReaderData.filesExchanges(id: Self.session), objectFields: ["documents": FakeReaderData.filesDocuments(folder: Self.root)]),
                                  .init(id: "other-q10", pane: "Other", exchanges: FakeReaderData.exchanges(id: "other-q10", turns: 2, seed: 4))], to: dir)
        let made = FixtureDocumentSource(FolderReaderSource(folder: dir), documents: files)
        let source: any ReaderSource
        if let gate { source = SlowOpen(base: made, gate: gate) } else { source = made }
        let m = ReaderModel(source: source, cacheDir: nil)
        m.documentWork.findPause = 0
        m.show(session: Self.session)
        await until { m.phase == .ready && m.whole }
        return m
    }

    func open(_ m: ReaderModel, _ id: String) async {
        m.showDocument(id)
        await until { m.documentContent != .opening && m.documentContent != .empty }
    }

    /// "Message about this file" with words selected in the plan, and the pointer the page writes once they are removed.
    func pointAtPlan(_ m: ReaderModel) async throws -> String {
        await open(m, ID.plan)
        let part = (m.documentController.storage.string as NSString).range(of: "Another point")
        try #require(part.location != NSNotFound)
        m.documentController.selectedRange = part
        m.messageAboutDocument()
        let file = try #require(m.currentDocument?.doc)
        return "Re the file \(file.dir)/plan.md, section \"What it says\""
    }

    @Test func removingThePassageOfAFileCommentTakesTheQuoteOutOfWhatIsSent() async throws {
        let m = try await ready()
        let (bar, clock) = BarFixtures.bar()
        m.bar = bar
        let about = try await pointAtPlan(m)
        bar.text = "why?"
        #expect(bar.outgoing == about + ", the part \"Another point\": why?")
        bar.dropPassage()
        #expect(bar.outgoing == about + ": why?")
        bar.press()
        clock.advance(5.1)
        try await BarFixtures.settle(bar)
        #expect(await (bar.sender as! FixtureSender).calls.map(\.text) == [about + ": why?"])
    }

    @Test func removingThePassageOfAnEditedFileCommentTakesTheQuoteOutOfTheBatch() async throws {
        let m = try await ready()
        let (bar, _) = BarFixtures.bar()
        m.bar = bar
        let about = try await pointAtPlan(m)
        let batch = try #require(bar.extensions.compactMap { $0 as? BatchExtension }.first)
        bar.text = "why?"
        batch.add()
        batch.edit(at: 0)
        bar.dropPassage()
        #expect(bar.outgoing == about + ": why?")
        batch.add()
        #expect(bar.outgoing == about + ": why?")
    }

    @Test func theTabCountsEveryFileNamedAndOpensTheNewestWithTheListFirst() async throws {
        let m = try await ready()
        // The page lists every file a turn names, a note and a kind nobody knows among them; a record that is missing is not one.
        #expect(m.documentsCount == 10 + FakeReaderData.filesMany, "\(m.listedDocuments.map(\.id))")
        #expect(!m.documentsOpen && m.documentContent == .empty, "nothing is read before the view is shown")
        m.open(tab: .documents)
        #expect(m.documentsOpen && m.documentsView.showsList && m.currentDocument?.id == ID.other)
        await until { m.documentContent == .markdown }
        #expect(m.documentContent == .markdown && m.documentController.turnCount == 1)
        m.open(tab: .conversation)
        #expect(!m.documentsOpen)
    }

    @Test func eachKindOfFileIsDrawnItsOwnWay() async throws {
        let m = try await ready()
        var system: [(String, DocKind)] = []
        m.onOpenExternal = { system.append(($0, $1)) }
        m.openDocuments()
        await open(m, ID.plan)
        #expect(m.documentContent == .markdown && !m.documentsView.showsList)
        await open(m, ID.numbers)
        guard case .source(let text) = m.documentContent else { Issue.record("\(m.documentContent)"); return }
        #expect(text.kind == "text" && text.text.hasPrefix("A made-up note."))
        await open(m, ID.shot)
        guard case .picture(_, let bytes) = m.documentContent else { Issue.record("\(m.documentContent)"); return }
        #expect(bytes == FixtureDocuments.picture && system.isEmpty, "a picture is shown here, not sent out")
        await open(m, ID.page)
        #expect(m.documentContent == .page && system.map(\.0) == ["\(Self.root)/site/index.html"] && system.map(\.1) == [.html], "a page chosen opens outside, as its chip did")
        await open(m, ID.gone)
        #expect(m.documentContent == .failed("The file could not be opened: That file is gone."))
        await open(m, ID.note)
        #expect(m.documentContent == .note(DocBrowse.noteText(why: "binary", size: 2048, limit: 0)))
    }

    @Test func theEditorTakesTextAndTheSystemTakesAPageOrAPicture() async throws {
        let m = try await ready()
        var editor: [String] = []
        var system: [String] = []
        m.onOpenFile = { editor.append($0) }
        m.onOpenExternal = { p, _ in system.append(p) }
        m.openDocuments()
        await open(m, ID.plan)
        let plan = try #require(m.currentDocument?.doc)
        #expect(m.canOpenInEditor(plan) && !m.canOpenAlone(plan))
        m.openInEditor()
        await open(m, ID.shot)
        let shot = try #require(m.currentDocument?.doc)
        #expect(!m.canOpenInEditor(shot) && m.canOpenAlone(shot))
        m.openAlone()
        #expect(editor == ["\(Self.root)/notes/plan.md"] && system == ["\(Self.root)/site/shot.png"])
        // A linked machine's file: the same path here is another file, so nothing here opens it.
        let far = DocumentRef(id: "other.0123456789", name: "plan.md", path: plan.path, dir: plan.dir)
        #expect(!m.canOpenInEditor(far) && !m.isLocal(far))
        m.openPath(inText: "/tmp/notes/named.md")
        #expect(editor.last == "/tmp/notes/named.md", "a path in this Mac's conversation opens in the Editor, as on the page inside Conn")
    }

    #if os(macOS)
    /// The page moves the keyboard to its composer only from a "message about" button, never on closing the view. No window on screen.
    @Test func closingTheViewGivesTheTextItsKeyboardBackUnlessThePersonTookTheMessageBox() async throws {
        let m = try await ready()
        let (bar, _) = BarFixtures.bar()
        m.bar = bar
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { withExtendedLifetime(window) {} }
        let content = try #require(window.contentView)
        let box = BarNSTextView()
        content.addSubview(m.controller.container)
        content.addSubview(box)
        bar.textView = box
        func closeAfter(_ inTheView: () -> Void) throws -> (textAtOpen: Bool, textAtClose: Bool, boxAtClose: Bool) {
            let text = try #require(m.controller.hostedTextView)
            let textAtOpen = window.makeFirstResponder(text)
            m.openDocuments()
            inTheView()
            m.closeDocuments()
            let holder = window.firstResponder
            return (textAtOpen, holder === text, holder === box)
        }
        let unasked = try closeAfter { window.makeFirstResponder(box) }
        #expect(unasked.textAtOpen && unasked.textAtClose)
        let used = try closeAfter { window.makeFirstResponder(box); bar.noteUse() }
        #expect(used.textAtOpen && used.boxAtClose)
        let asked = try closeAfter { m.messageAboutDocument(); window.makeFirstResponder(box) }
        #expect(asked.textAtOpen && asked.boxAtClose)
    }
    #endif

    @Test func backToTheTurnClosesTheView() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        #expect(m.currentDocument?.turn == FakeReaderData.uid(Self.session, 5), "the last turn that named it")
        m.backToTurn()
        #expect(!m.documentsOpen)
    }

    @Test func theFolderFollowsTheOpenFileAndAFileOpenedThereJoinsTheList() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        m.setFolderView(true)
        await until { m.folderView.listing != nil && m.folderView.pinsLoaded }
        #expect(m.folderView.listing?.path == "\(Self.root)/notes")
        m.browse(to: Self.root)
        await until { m.folderView.listing?.path == Self.root }
        #expect(m.folderView.listing?.entries.contains { $0.name == "code" && $0.kind == "dir" } == true && m.folderView.back == "\(Self.root)/notes")
        let before = m.documentsCount
        m.openFolderFile(FixtureDocuments.code)
        await until { if case .source = m.documentContent { return true } else { return false } }
        guard case .source(let code) = m.documentContent else { Issue.record("\(m.documentContent) \(m.folderView.error)"); return }
        #expect(code.kind == "code" && code.label == "Swift" && m.documentsCount == before + 1)
        #expect(m.currentDocument?.by == "opened" && m.folderView.listing?.path == Self.root, "the folder stays where it was")
        #expect(m.currentDocument?.at == 1_796_000_040, "listed at the file's own time, not the time it was opened")
        m.openFolderFile("\(Self.root)/nothing.md")
        await until { !m.folderView.error.isEmpty }
        #expect(m.folderView.error == "That file is gone." && m.folderWayBack == "\(Self.root)/notes", "back to where the person came from")
    }

    @Test func theFolderSearchFindsFilesAndOpensAFolderItFinds() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        m.setFolderView(true)
        await until { m.folderView.listing != nil }
        m.browse(to: Self.root)
        await until { m.folderView.listing?.path == Self.root }
        m.typeInFolderSearch("part")
        await until { m.folderMatches != nil }
        #expect(m.folderMatches?.results.count == FakeReaderData.filesMany, "\(m.folderMatches?.results.map(\.name) ?? [])")
        m.typeInFolderSearch("")
        #expect(m.folderView.found == nil && !m.folderView.searching)
        m.typeInFolderSearch("sit")
        await until { m.folderMatches != nil }
        let site = try #require(m.folderMatches?.results.first)
        m.openMatch(site)
        await until { m.folderView.listing?.path == "\(Self.root)/site" }
        #expect(m.folderView.query.isEmpty && m.folderView.listing?.entries.count == 2)
    }

    @Test func aPinIsAWriteThatFollowsTheWritesSetting() async throws {
        let files = FixtureDocuments()
        let m = try await ready(files)
        m.openDocuments()
        await open(m, ID.plan)
        m.setFolderView(true)
        await until { m.folderView.pinsLoaded }
        #expect(m.pinnedHere.map(\.state) == ["ok", "gone"])
        m.changePin(add: true, path: "\(Self.root)/code")
        #expect(m.folderView.pinsError == ReaderWriteError.writesOff.plain && m.pinnedHere.count == 2)
        #expect(!m.canPin && m.pinOffWords == ReaderWriteError.writesOff.plain, "the buttons are off and say why")
        m.hasPicker = false
        #expect(m.pinOffWords == "Pin folders from the Reader column.", "a Watch column has no writer whatever the setting")
        m.writer = FixtureReaderWriter { _, json in files.changePins(json) }
        #expect(m.canPin)
        m.changePin(add: true, path: "\(Self.root)/code")
        await until { !m.folderView.pinsBusy }
        #expect(m.pinnedHere.map(\.name) == ["notes", "moved", "code"] && m.folderView.pinsError.isEmpty)
        m.changePin(add: false, path: "\(Self.root)/moved")
        await until { !m.folderView.pinsBusy }
        #expect(m.pinnedHere.map(\.name) == ["notes", "code"])
    }

    @Test func anotherConversationStartsClean() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        m.show(session: "other-q10")
        await until { m.phase == .ready && m.whole && m.session == "other-q10" }
        #expect(!m.documentsOpen && m.listedDocuments.isEmpty && m.documentContent == .empty && m.documentController.turnCount == 0 && m.folderView == FolderState())
    }

    @Test func aFileOpenedFromAFolderStaysListedForItsOwnConversation() async throws {
        let m = try await ready()
        m.openDocuments()
        m.openFolderFile(FixtureDocuments.code)
        await until { m.currentDocument?.doc.path == FixtureDocuments.code }
        let opened = try #require(m.currentDocument?.id)
        func row() -> String? { m.listedDocuments.first { $0.id == opened }?.by }
        #expect(row() == "opened")
        m.show(session: "other-q10")
        await until { m.phase == .ready && m.whole }
        #expect(row() == nil, "another conversation does not list it")
        m.show(session: Self.session)
        await until { m.phase == .ready && m.whole }
        #expect(row() == "opened")
        m.reload()
        await until { m.phase == .ready && m.whole }
        #expect(row() == "opened")
    }

    @Test func goingToTheNewestTurnOrAQueuedReplyShowsTheConversation() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        m.scrollToNewest()
        #expect(!m.documentsOpen)
        m.openDocuments()
        m.goToReply(FakeReaderData.uid(Self.session, 5))
        #expect(!m.documentsOpen)
    }

    @Test func aFileThatAnswersLateDoesNotBringTheViewBack() async throws {
        let gate = Gate()
        let m = try await ready(slow: gate)
        m.openDocuments()
        await open(m, ID.plan)
        m.openFolderFile(FixtureDocuments.code)
        m.closeDocuments()
        gate.release()
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!m.documentsOpen, "the person went back to the conversation")
    }

    @Test func aFileThatAnswersLateDoesNotReplaceTheFileChosenSince() async throws {
        let gate = Gate()
        let m = try await ready(slow: gate)
        m.openDocuments()
        await open(m, ID.plan)
        m.openFolderFile(FixtureDocuments.code)
        await open(m, ID.numbers)
        gate.release()
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(m.currentDocument?.id == ID.numbers)
    }

    @Test func aPinMadeElsewhereIsThereWhenTheViewIsOpenedAgain() async throws {
        let files = FixtureDocuments()
        let m = try await ready(files)
        m.openDocuments()
        await open(m, ID.plan)
        m.setFolderView(true)
        await until { m.folderView.pinsLoaded }
        _ = files.changePins(["op": "add", "path": "\(Self.root)/code"])
        m.closeDocuments()
        m.openDocuments()
        await until { m.pinnedHere.count == 3 }
        #expect(m.pinnedHere.map(\.name) == ["notes", "moved", "code"])
    }

    @Test func aChoiceMadeInOneReaderIsTakenUpByTheOthers() async throws {
        let a = try await ready(), b = try await ready()
        b.documentsChoice = a.documentsChoice
        b.openDocuments()
        await open(b, ID.plan)
        a.setFolderView(true)
        await until { b.folderView.listing != nil }
        #expect(b.folderView.listing?.path == "\(Self.root)/notes")
    }

    @Test func aFileTooBigToShowSaysItsSize() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        m.setFolderView(true)
        m.openFolderFile(FixtureDocuments.huge)
        await until { if case .note = m.documentContent { return true } else { return false } }
        guard case .note(let words) = m.documentContent else { Issue.record("\(m.documentContent) \(m.folderView.error)"); return }
        #expect(words.contains("over the") && words.hasSuffix("Open it in the editor."), "\(words)")
    }

    @Test func backToTheTurnIsTheChipsTurnNotTheLastThatNamedTheFile() async throws {
        let m = try await ready()
        let first = FakeReaderData.uid(Self.session, 0), last = FakeReaderData.uid(Self.session, 5)
        m.showDocument(ID.plan, from: first)
        #expect(m.turnBehind == first)
        m.closeDocuments()
        m.openDocuments()
        #expect(m.turnBehind == first, "the tab keeps it")
        m.showDocument(ID.numbers)
        m.showDocument(ID.plan)
        #expect(m.turnBehind == last, "chosen in the list: the last turn that named it")
    }

    @Test func aPathInALinkedMachinesConversationIsNeverThisMacsFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-docs-far-\(UUID().uuidString)")
        let far = FakeReaderData.Conversation(id: "far-q10", pane: "Far", exchanges: FakeReaderData.exchanges(id: "far-q10", turns: 2, seed: 4), entryFields: ["machine": "other"])
        try FakeReaderData.write([far], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir), documents: FixtureDocuments()), cacheDir: nil)
        var editor: [String] = []
        m.onOpenFile = { editor.append($0) }
        m.show(session: "far-q10")
        await until { m.phase == .ready && m.whole }
        #expect(m.entry?.machine == "other")
        m.openPath(inText: "/tmp/notes/plan.md")
        #expect(editor.isEmpty && !m.documentsOpen)
    }

    @Test func thePinnedFoldersAreReadAgainWhenTheFolderMovesToAnotherMachine() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        m.setFolderView(true)
        await until { m.folderView.pinsLoaded }
        // As after a look at a linked machine's file: the next file is this machine's again.
        m.folderView.machine = "other"
        m.folderView.followed = nil
        m.followDocument()
        #expect(m.folderView.pinsLoading, "the list held may lack this machine's pins")
    }

    @Test func theMadeUpNewestTurnsCarryTheirFilesAsTheReadersBuildDoes() throws {
        let id = "long-q10"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-docs-newest-\(UUID().uuidString)")
        let filler = FakeReaderData.exchanges(id: "filler", turns: 1, seed: 1)[0].merging(["reply": String(repeating: "made up words ", count: 1500)]) { _, new in new }
        let before = (100..<140).map { n in filler.merging(["uid": FakeReaderData.uid(id, n)]) { _, new in new } }
        try FakeReaderData.write([.init(id: id, pane: "Long", exchanges: before + FakeReaderData.filesExchanges(id: id),
                                        objectFields: ["documents": FakeReaderData.filesDocuments(folder: Self.root)])], to: dir)
        let newest = try LiveConversation.decode(try Data(contentsOf: dir.appendingPathComponent("n/\(id).json")))
        #expect(DocFiles.entries(from: newest.turns).count == 10 + FakeReaderData.filesMany)
    }

    @Test func aPictureChosenInAFolderIsChosenAgainWhenTheReaderForgotIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-docs-forgot-\(UUID().uuidString)")
        var exchange = FakeReaderData.exchange("forgot-q10", 0, at: 1_796_000_000, reply: "Here is plan.md.", input: "The plan?", steps: 0)
        exchange["documents"] = [ID.plan]
        let plan = try #require(FakeReaderData.filesDocuments(folder: Self.root)[ID.plan])
        try FakeReaderData.write([.init(id: "forgot-q10", pane: "Forgot", exchanges: [exchange], objectFields: ["documents": [ID.plan: plan]])], to: dir)
        let source = Forgetful(FixtureDocumentSource(FolderReaderSource(folder: dir)))
        let m = ReaderModel(source: source, cacheDir: nil)
        m.show(session: "forgot-q10")
        await until { m.phase == .ready && m.whole }
        m.openDocuments()
        await open(m, ID.plan)
        let drawn = { () -> Bool in if case .picture = m.documentContent { return true } else { return false } }
        m.openFolderFile("\(Self.root)/site/shot.png")
        await until { drawn() }
        #expect(drawn(), "\(m.documentContent) \(m.folderView.error)")
        source.forget()
        await open(m, ID.plan)
        await open(m, ID.shot)
        #expect(drawn(), "\(m.documentContent)")
    }

    @Test func theViewSChoicesAreKept() async throws {
        let m = try await ready()
        var kept: [DocumentsChoice.Value] = []
        m.documentsChoice.onChanged = { kept.append($0) }
        m.setFolderView(true)
        m.setFolderView(true)
        m.setDocumentGrouping(byFolder: true)
        #expect(kept.map(\.folderView) == [true, true] && kept.last?.byFolder == true, "a choice made again is not written again")
    }

    @Test func theContentsListIsOpenForOneFileAndAnotherStartsFolded() async throws {
        let m = try await ready()
        var kept = 0
        m.documentsChoice.onChanged = { _ in kept += 1 }
        m.openDocuments()
        await open(m, ID.plan)
        #expect(!m.contentsOpen)
        m.setContentsOpen(true)
        m.reloadDocument()
        #expect(m.contentsOpen, "a redraw of the same file keeps it")
        await open(m, ID.other)
        #expect(!m.contentsOpen)
        await open(m, ID.plan)
        #expect(!m.contentsOpen, "another file was on screen since")
        m.setContentsOpen(true)
        m.jump(toHeading: 1)
        #expect(!m.contentsOpen && kept == 0, "a heading chosen folds it, and it is not one of the kept choices")
    }

    @Test func eachHeadingOfTheFileOnScreenIsAtItsWordsInTheViewsText() async throws {
        let m = try await ready()
        m.openDocuments()
        await open(m, ID.plan)
        let text = m.documentController.storage.string as NSString
        #expect(m.documentHeadings.count == 4)
        for h in m.documentHeadings { #expect(text.substring(from: h.offset).hasPrefix(h.words), "\(h.words)") }
    }

    @Test func showingAFileOpensItsGroupAmongTheFoldedOnes() async throws {
        let m = try await ready()
        m.openDocuments()
        m.foldAllGroups(wide: true)
        m.foldAllGroups(wide: true)
        #expect(m.openGroups(wide: true).isEmpty)
        m.showDocument(ID.plan)
        let home = try #require(m.documentGroups.first { $0.files.contains { $0.id == ID.plan } })
        #expect(m.openGroups(wide: true) == [home.key])
    }

    @Test func aFileThatArrivesWhileTheFolderShowsIsFollowed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-docs-late-\(UUID().uuidString)")
        var exchanges = FakeReaderData.exchanges(id: "late-q10", turns: 2, seed: 4)
        let conversation = { FakeReaderData.Conversation(id: "late-q10", pane: "Late", exchanges: exchanges, objectFields: ["documents": FakeReaderData.filesDocuments(folder: Self.root)]) }
        try FakeReaderData.write([conversation()], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.show(session: "late-q10")
        await until { m.phase == .ready && m.whole }
        m.setFolderView(true)
        m.openDocuments()
        #expect(m.listedDocuments.isEmpty && m.folderView.path.isEmpty)
        var late = FakeReaderData.exchange("late-q10", 2, at: 1_796_100_000, reply: "Here is plan.md.", input: "The plan?", steps: 0)
        late["documents"] = [ID.plan]; late["verdict"] = "no-action"
        exchanges.append(late)
        try FakeReaderData.write([conversation()], to: dir)
        await m.pollOnce()
        await until { m.folderView.listing != nil }
        #expect(m.folderView.listing?.path == "\(Self.root)/notes")
    }
}
