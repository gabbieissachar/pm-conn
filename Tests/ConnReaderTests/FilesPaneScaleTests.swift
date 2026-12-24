import Testing
import Foundation
@testable import ConnReader

/// ROADMAP N275: the Documents view's list over a leader's home of 24,058 files in 614 tasks, 92 of them in no task, the size it froze at. Each step is
/// what the pane reads from the model for one thing a person does, timed. The bounds are some ten times what a step takes in a debug build on a busy
/// Mac, and a fraction of what it took while every read walked every file.
@Suite("Native reader: the Documents list of a very big home", .serialized) @MainActor struct FilesPaneScaleTests {
    func until(_ timeout: Double = 300, _ done: () -> Bool) async { let t = Date(); while !done() && Date().timeIntervalSince(t) < timeout { try? await Task.sleep(nanoseconds: 20_000_000) } }

    /// What one drawing of the pane asks of the model: the groups, which are open, whether each head on screen holds the file on screen, and whether each
    /// row on screen is that file.
    func draw(_ m: ReaderModel) -> Int {
        let groups = m.documentGroups
        let open = m.openGroups(wide: false)
        var marked = 0
        for group in groups.prefix(20) where group.files.contains(where: { $0.id == m.currentDocument?.id }) { marked += 1 }
        for entry in groups.prefix(1).flatMap({ $0.files.prefix(40) }) where entry.id == m.currentDocument?.id { marked += 1 }
        _ = groups.allSatisfy { open.contains($0.key) }
        return marked
    }

    /// Eight times the bounds on a hosted CI Mac: it is slower, the whole suite runs beside this test, and typing took 6.05 s of its 6 there.
    static let slack = ProcessInfo.processInfo.environment["CI"] == nil ? 1.0 : 8.0

    func seconds(_ body: () async -> Void) async -> Double { let t = Date(); await body(); return Date().timeIntervalSince(t) }

    @Test func everyActionReadsTheListWithoutWalkingItAgain() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-files-scale-\(UUID().uuidString)")
        try FakeReaderData.write([FakeReaderData.bigHomeConversation()], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.show(session: FakeReaderData.bigHomeSession)
        await until { m.phase == .ready && m.whole }
        let conversation = try LiveConversation.decode(Data(contentsOf: dir.appendingPathComponent("s/\(FakeReaderData.bigHomeSession).json")))
        try #require(m.listedDocuments.count == 24_058 && m.groupsByTask)
        let groups = m.documentGroups
        #expect(groups.count == 615 && groups.last?.files.count == 92)
        #expect(DocBrowse.countLine(files: m.listedDocuments.count, groups: groups, byTask: true) == "24058 files in 614 tasks, 92 in no task")

        let opening = await seconds { m.openDocuments(); _ = draw(m) }
        #expect(opening < 2 * Self.slack, "opening the view: \(opening) s")
        let drawing = await seconds { for _ in 0..<3 { _ = draw(m) } }
        #expect(drawing < 1 * Self.slack, "three drawings of the list: \(drawing) s")

        var found = 0
        let typing = await seconds {
            var typed = ""
            for letter in "made-up-000" { typed.append(letter); m.documentsView.query = typed; found = m.foundDocuments.count; found = m.foundDocuments.count }
        }
        #expect(found > 0 && typing < 6 * Self.slack, "typing eleven letters: \(typing) s, \(found) found")
        m.documentsView.query = ""

        let chips = await seconds {
            for type in [FileType.image, .md, .html] { m.documentsView.type = type; found = m.foundDocuments.count; found = m.foundDocuments.count }
            m.documentsView.type = nil
            _ = draw(m)
        }
        #expect(found == 1_474 && chips < 3 * Self.slack, "the type chips: \(chips) s, \(found) pages")

        let unfolding = await seconds { m.foldAllGroups(wide: false); _ = draw(m) }
        #expect(m.openGroups(wide: false).count == 615 && unfolding < 1 * Self.slack, "Unfold all: \(unfolding) s")

        // Unlike the steps above, this one waits for the main thread, which every other test wants too: 2.4 s on a hosted CI Mac. The old code took 184.
        let updating = await seconds { for _ in 0..<3 { await m.apply(conversation); _ = draw(m) } }
        #expect(updating < 20, "three live updates with nothing new: \(updating) s")
        // Said when it passes too, so a log shows how near a bound a step came.
        print("files scale, seconds: opening \(opening), drawing \(drawing), typing \(typing), chips \(chips), unfolding \(unfolding), updating \(updating)")
    }

    func made(_ home: FakeReaderData.BigHome, in dir: URL) throws -> LiveConversation {
        try FakeReaderData.write([FakeReaderData.bigHomeConversation(home)], to: dir)
        return try LiveConversation.decode(Data(contentsOf: dir.appendingPathComponent("s/\(FakeReaderData.bigHomeSession).json")))
    }

    func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("reader-files-scale-\(UUID().uuidString)") }

    /// A reader that has the whole of a made-up home of this shape on screen.
    func open(_ home: FakeReaderData.BigHome) async throws -> ReaderModel {
        let dir = folder()
        try FakeReaderData.write([FakeReaderData.bigHomeConversation(home)], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.show(session: FakeReaderData.bigHomeSession)
        await until { m.phase == .ready && m.whole }
        try #require(m.listedDocuments.count == home.files && m.groupsByTask)
        return m
    }

    /// The made list's lookups and its find give what walking the files gave before.
    @Test func theMadeListAnswersAsAWalkOfItsFilesDid() throws {
        let conversation = try made(FakeReaderData.BigHome().scaled(10), in: folder())
        let leader = try #require(conversation.leader)
        for byTask in [true, false] {
            let list = DocumentList(DocumentListInputs(named: DocFiles.entries(from: conversation.turns), documents: conversation.documents, leader: leader, byTask: byTask))
            try #require(!list.entries.isEmpty && list.byTask == byTask)
            for entry in list.entries {
                #expect(list.entry(entry.id) == entry)
            }
            for entry in stride(from: 0, to: list.entries.count, by: max(1, list.entries.count / 40)).map({ list.entries[$0] }) {
                #expect(list.group(of: entry.id) == list.groups.first { $0.files.contains { $0.id == entry.id } }?.key)
            }
            #expect(list.entry("0000000000") == nil && list.group(of: nil) == nil)
            var finder = DocumentFinder(list)
            for query in ["", "made-up-000", "TASK 3", "evidence png", "no such words"] {
                for type in [FileType?.none, .image, .md, .html] {
                    let walked = DocBrowse.find(list.entries, query: query, type: type, extra: byTask ? { DocBrowse.taskText($0, leader: leader, machine: nil) } : nil)
                    #expect(finder.matches(query: query, type: type) == walked, "byTask=\(byTask) query=\(query) type=\(String(describing: type))")
                }
            }
        }
    }

    /// The header's picker on a list too long for a menu of every file: the files of the group on screen, the other groups, and nothing that grows with
    /// the list.
    @Test func thePickerOfALongListIsShort() throws {
        let conversation = try made(FakeReaderData.BigHome(), in: folder())
        let leader = try #require(conversation.leader)
        let list = DocumentList(DocumentListInputs(named: DocFiles.entries(from: conversation.turns), documents: conversation.documents, leader: leader, byTask: true))
        let first = try #require(list.groups.first)
        #expect(first.files.count == 400)
        let short = try #require(DocBrowse.shortPicker(list.groups, count: list.entries.count, current: first.files.last?.id, home: first.key))
        #expect(short.home == first && short.files == first.files)
        #expect(short.others.count == 100 && Array(short.others.dropLast()) == Array(list.groups[1..<100]))
        #expect(short.others.last == list.groups.last, "the files in no task stay in the menu")
        // A group longer than the menu holds still has the file on screen in it, after the newest.
        let loose = try #require(list.groups.last)
        let long = DocBrowse.Group(key: loose.key, title: "", line: "", taskID: "", live: false, help: "", pickerTitle: "", loose: true, byTask: true,
                                   files: list.entries.reversed(), at: 0)
        let oldest = try #require(long.files.last)
        let own = try #require(DocBrowse.shortPicker([long], count: list.entries.count, current: oldest.id, home: long.key))
        #expect(own.files.count == 401 && own.files.last == oldest && own.others.isEmpty)
        #expect(DocBrowse.shortPicker(list.groups, count: DocBrowse.pickerWhole, current: nil, home: nil) == nil, "a short list keeps the menu of every file")
        #expect(DocBrowse.pickerOthers(byTask: false) == "Newest file of another folder" && DocBrowse.pickerRest(24_058) == "All 24058 files are in the list")
    }

    /// A list made off the main thread lands only when nothing newer was asked for meanwhile: not over a choice the person made, not on another conversation.
    @Test func aListThatArrivesLateIsDropped() async throws {
        let home = FakeReaderData.BigHome().scaled(10)
        var grown = home
        grown.files += 1
        let dir = folder()
        let first = try made(home, in: dir), second = try made(grown, in: folder())
        try FakeReaderData.write([FakeReaderData.bigHomeConversation(home)], to: dir)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: dir)), cacheDir: nil)
        m.show(session: FakeReaderData.bigHomeSession)
        await until { m.phase == .ready && m.whole }
        try #require(m.listedDocuments.count == home.files && m.groupsByTask)

        var asked = m.documentWork.listRequest
        let newer = Task { await m.apply(second) }
        while m.documentWork.listRequest == asked { await Task.yield() }
        m.setDocumentGrouping(byFolder: true)  // the person, while the newer list is being made
        await newer.value
        #expect(!m.documentList.byTask && m.listedDocuments.count < home.files, "the person's list by folder stays: \(m.listedDocuments.count) files")

        m.setDocumentGrouping(byFolder: false)
        #expect(m.listedDocuments.count == grown.files, "back by task, the newer files are listed")
        asked = m.documentWork.listRequest
        let older = Task { await m.apply(first) }
        while m.documentWork.listRequest == asked { await Task.yield() }
        m.show(session: nil)  // another conversation, or none
        await older.value
        #expect(m.listedDocuments.isEmpty, "no list lands after the conversation left: \(m.listedDocuments.count) files")

        m.show(session: FakeReaderData.bigHomeSession)
        await until { m.phase == .ready && m.whole }
        try #require(m.listedDocuments.count == home.files)
        asked = m.documentWork.listRequest
        let closing = Task { await m.apply(second) }
        while m.documentWork.listRequest == asked { await Task.yield() }
        m.release()  // a Watch column closes while its list is being made
        await closing.value
        #expect(m.listedDocuments.count == home.files, "a released column takes no late list: \(m.listedDocuments.count) files")
    }

    /// Which groups are open is read without walking the files, wherever the file on screen is.
    @Test func theOpenGroupsAreReadWithoutAWalk() async throws {
        let m = try await open(FakeReaderData.BigHome())
        let loose = try #require(m.documentGroups.last)
        m.openDocuments()
        m.documentsView.selected = try #require(loose.files.last).id
        m.documentsView.openGroups = nil
        var open = Set<String>()
        let reading = await seconds { for _ in 0..<300 { open = m.openGroups(wide: true) } }
        #expect(open == [m.documentGroups[0].key, loose.key])
        #expect(reading < 0.5 * Self.slack, "300 reads of the open groups: \(reading) s")
    }

    /// A live update while a find is on brings the find's files and words with its list, so the pane does not make them on the main thread.
    @Test func aLiveUpdateDuringAFindBringsItsWords() async throws {
        var home = FakeReaderData.BigHome().scaled(10)
        let m = try await open(home)
        m.openDocuments()
        m.documentsView.query = "made-up-000"
        #expect(!m.foundDocuments.isEmpty)
        home.files += 1
        await m.apply(try made(home, in: folder()))
        #expect(m.listedDocuments.count == home.files)
        #expect(m.documentWork.finder?.list === m.documentList, "the finder of the new list is there before anything asks for a match")
        let leader = try #require(m.documentList.leader)
        #expect(m.foundDocuments == DocBrowse.find(m.listedDocuments, query: "made-up-000", type: nil) { DocBrowse.taskText($0, leader: leader, machine: nil) })
    }
}
