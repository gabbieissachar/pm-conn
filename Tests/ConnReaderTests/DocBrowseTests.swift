import Testing
import Foundation
@testable import ConnReader

/// Slice Q10's rules against the answers the web page's own code gives for made-up files and folders (`DocFilesParityData`, written by
/// `tools/docfiles-parity.js`), and the rules that generator does not cover (`taskDocuments`, the type buttons, the count lines), ported by hand.
@Suite("Native reader: the Documents tab's rules") struct DocBrowseTests {
    struct Doc: Decodable {
        let name: String?; let dir: String?; let kind: String?; let why: String?; let path: String?; let size: Int?; let limit: Int?
    }
    struct Parity: Decodable {
        struct Entry: Decodable { let id: String; let at: Double; let index: Int }
        struct Lead: Decodable {
            struct Task: Decodable { let title: String?; let state: String?; let more: Int? }
            let dir: String; let tasks: [String: Task]
        }
        struct Path: Decodable { let dir: String; let title: String; let above: String; let tail: String; let task: String?; let inside: String; let `where`: String; let icon: String }
        struct TaskGroup: Decodable {
            struct Task: Decodable { let id: String; let title: String; let state: String; let known: Bool; let more: Int }
            let key: String; let task: Task?; let files: [String]; let at: Double
        }
        struct Group: Decodable { let key: String; let single: Bool; let files: [String]; let at: Double }
        struct Opened: Decodable { let wide: Bool; let current: String?; let open: [String] }
        struct Mark: Decodable { let text: String; let query: String; let ranges: [[Int]] }
        struct Find: Decodable { let query: String; let kind: String; let narrowing: Bool; let ids: [String]; let byTask: [String] }
        struct Listing: Decodable {
            struct Raw: Decodable {
                struct Item: Decodable { let name: String; let kind: String; let size: Int?; let mtime: Double? }
                let path: String; let shown: String?; let parent: String?; let parent_name: String?; let entries: [Item]; let truncated: Bool?
            }
            struct Row: Decodable { let name: String; let kind: String; let path: String; let dir: Bool; let current: Bool }
            struct Up: Decodable { let path: String; let label: String }
            let listing: Raw; let rows: [Row]; let up: Up?; let line: String; let count: String
        }
        struct FindInput: Decodable { let typed: String; let run: Bool; let text: String; let hint: String }
        struct Answer: Decodable {
            struct Raw: Decodable {
                struct Item: Decodable { let path: String; let name: String; let kind: String }
                let results: [Item]; let truncated: Bool?; let partial: Bool?
            }
            struct Row: Decodable { let parent: String; let under: String; let `where`: String }
            let answer: Raw; let rows: [Row]; let count: String; let note: String
        }
        struct Words: Decodable { let emptyFind: String; let emptyFindHere: String; let placeholder: String; let placeholderHere: String }
        struct Pin: Decodable { let path: String; let name: String; let shown: String?; let state: String? }
        struct PinRow: Decodable { let path: String; let note: String; let opens: Bool; let current: Bool }
        struct PinMatch: Decodable { let typed: String; let paths: [String] }
        struct Size: Decodable { let bytes: Int; let text: String }
        struct Source: Decodable { let text: String; let lines: Int }
        struct Note: Decodable { let doc: Doc; let text: String }
        struct Parent: Decodable { let path: String; let parent: String }
        struct Folder: Decodable { let doc: Doc; let folder: String }
        struct Mode: Decodable {
            struct Session: Decodable { struct L: Decodable { let dir: String }; let leader: L? }
            let session: Session; let stored: String?; let mode: String
        }
        struct Contents: Decodable {
            struct Row: Decodable { let indent: Int; let text: String }
            let name: String; let source: String; let headings: Int; let list: [Row]
        }
        let docs: [String: Doc]; let entries: [Entry]; let leader: Lead; let kinds: [[String]]; let paths: [Path]
        let groups: [Group]; let opened: [Opened]; let marks: [Mark]; let taskGroups: [TaskGroup]; let counts: [String: Int]; let finds: [Find]; let listings: [Listing]; let findInputs: [FindInput]
        let answers: [Answer]; let words: Words; let pins: [Pin]; let pinRows: [PinRow]; let pinMatches: [PinMatch]; let sizes: [Size]
        let sources: [Source]; let notes: [Note]; let parents: [Parent]; let folders: [Folder]; let modes: [Mode]; let contents: [Contents]
    }

    static let parity = try! JSONDecoder().decode(Parity.self, from: Data(DocFilesParityData.json.utf8))
    var p: Parity { Self.parity }

    func ref(_ id: String) -> DocumentRef {
        let d = p.docs[id]!
        return DocumentRef(id: id, name: d.name ?? "", dir: d.dir ?? "", kind: d.kind ?? "", why: d.why ?? "")
    }
    var entries: [DocFiles.Entry] { p.entries.map { DocFiles.Entry(doc: ref($0.id), at: $0.at, order: $0.index) } }
    var leader: Leader {
        Leader(dir: p.leader.dir, tasks: p.leader.tasks.mapValues { Leader.Task(title: $0.title ?? "", state: $0.state ?? "", more: $0.more ?? 0) })
    }

    // MARK: The page's answers

    @Test func theTypesAreThePagesAndInItsOrder() {
        #expect(p.kinds == [["all", "All"]] + FileType.allCases.map { [$0.rawValue, $0.label] })
        let counted = DocBrowse.counts(entries)
        for t in FileType.allCases { #expect(counted[t] ?? 0 == p.counts[t.rawValue] ?? 0, "count of \(t.rawValue)") }
    }

    @Test func foldersTasksAndMarksOfEveryCase() {
        let ids = p.entries.map(\.id)
        // The page's own marks (`template.html` DOC_ICON).
        let marks = ["md": "\u{25A4}", "html": "\u{25E7}", "image": "\u{25A3}", "code": "\u{2039}\u{203A}", "text": "\u{2261}", "note": "\u{25CC}", "binary": "\u{25CC}", "secret": "\u{2298}"]
        for (i, want) in p.paths.enumerated() {
            let d = i < ids.count ? ref(ids[i]) : DocumentRef(id: "x", dir: want.dir)
            #expect(DocFiles.title(want.dir) == want.title, "title of \(want.dir)")
            #expect(DocFiles.above(want.dir) == want.above, "above \(want.dir)")
            #expect(DocFiles.tail(want.dir) == want.tail, "tail of \(want.dir)")
            #expect(DocBrowse.taskID(want.dir, leader: leader) == want.task, "task of \(want.dir)")
            #expect(DocBrowse.inside(want.dir, leader: leader) == want.inside, "inside \(want.dir)")
            #expect(DocBrowse.taskWhere(d, leader: leader, machine: nil) == want.where, "where \(want.dir)")
            #expect(DocBrowse.icon(kind: DocBrowse.kind(of: d), why: d.why) == marks[want.icon], "mark of \(d.name)")
        }
    }

    @Test func theGroupsByFolderAndWhichStartOpenAreThePages() {
        let groups = DocFiles.groups(entries)
        #expect(groups.map(\.key) == p.groups.map(\.key))
        for (g, want) in zip(groups, p.groups) {
            #expect(g.files.map(\.id) == want.files && g.single == want.single && g.at == want.at, "group \(want.key)")
        }
        let drawn = DocBrowse.folderGroups(entries)
        for want in p.opened {
            #expect(DocBrowse.opened(drawn, current: want.current, wide: want.wide) == Set(want.open), "open at \(want.current ?? "no file"), wide \(want.wide)")
        }
    }

    @Test func theFoundWordsAreMarkedWhereThePageMarksThem() {
        for want in p.marks { #expect(DocFiles.marks(want.text, query: want.query) == want.ranges.map { $0[0]..<$0[1] }, "\(want.query) in \(want.text)") }
    }

    @Test func theGroupsByTaskAreThePages() {
        let groups = DocBrowse.taskGroups(entries, leader: leader, machine: nil)
        #expect(groups.map(\.key) == p.taskGroups.map(\.key))
        for (g, want) in zip(groups, p.taskGroups) {
            #expect(g.files.map(\.id) == want.files, "files of \(want.key)")
            #expect(g.at == want.at, "time of \(want.key)")
            #expect(g.task.map { [$0.id, $0.title, $0.state] } == want.task.map { [$0.id, $0.title, $0.state] }, "task of \(want.key)")
            #expect(g.task?.known == want.task?.known && g.task?.more == want.task?.more, "backlog of \(want.key)")
        }
    }

    @Test func findingNarrowsAsThePageDoes() {
        for want in p.finds {
            let type = FileType(rawValue: want.kind)
            #expect(DocBrowse.narrowing(query: want.query, type: type) == want.narrowing, "narrowing \(want.query) \(want.kind)")
            #expect(DocBrowse.find(entries, query: want.query, type: type).map(\.id) == want.ids, "find \(want.query) \(want.kind)")
            let byTask = DocBrowse.find(entries, query: want.query, type: type) { DocBrowse.taskText($0, leader: leader, machine: nil) }
            #expect(byTask.map(\.id) == want.byTask, "find by task \(want.query) \(want.kind)")
        }
    }

    @Test func aFoldersRowsLineCountAndWayUp() {
        for want in p.listings {
            let l = want.listing
            let listing = FolderListing(path: l.path, shown: l.shown ?? "", parent: l.parent ?? "", parentName: l.parent_name ?? "",
                                        entries: l.entries.map { FolderEntry(name: $0.name, kind: $0.kind, size: $0.size ?? 0, mtime: $0.mtime ?? 0) }, truncated: l.truncated ?? false)
            let rows = DocBrowse.folderRows(listing, current: "/home/demo/workspace/site/page.html")
            #expect(rows.map(\.path) == want.rows.map(\.path), "rows of \(l.path)")
            #expect(rows.map(\.current) == want.rows.map(\.current), "the open file in \(l.path)")
            #expect(rows.map(\.isDirectory) == want.rows.map(\.dir), "folders of \(l.path)")
            #expect(DocBrowse.upRow(listing)?.path == want.up?.path && DocBrowse.upRow(listing)?.label == want.up?.label, "up from \(l.path)")
            #expect(DocBrowse.folderLine(shown: listing.shown, path: listing.path) == want.line, "line of \(l.path)")
            #expect(DocBrowse.folderCount(folders: listing.folders, files: listing.files, truncated: listing.truncated) == want.count, "count of \(l.path)")
        }
    }

    @Test func theFoldersSearchBoxAndItsMatches() {
        for want in p.findInputs {
            let got = DocBrowse.findInput(want.typed)
            #expect(got == DocBrowse.FindInput(run: want.run, text: want.text, hint: want.hint), "typed \(want.typed.prefix(20))")
        }
        for want in p.answers {
            #expect(DocBrowse.findCount(want.answer.results.count, truncated: want.answer.truncated ?? false) == want.count)
            #expect((want.answer.partial == true ? DocBrowse.findPartial : "") == want.note)
            for (item, row) in zip(want.answer.results, want.rows) {
                #expect(DocBrowse.parent(of: item.path) == row.parent)
                #expect(DocBrowse.foundWhere(row.where) == row.under)
            }
        }
        #expect(DocBrowse.findEmpty("plan", folder: "site") == p.words.emptyFind)
        #expect(DocBrowse.findEmpty("plan", folder: "") == p.words.emptyFindHere)
        #expect(DocBrowse.findPlaceholder("site") == p.words.placeholder)
        #expect(DocBrowse.findPlaceholder("") == p.words.placeholderHere)
    }

    @Test func pinnedFoldersMatchAndSayWhyTheyDoNotOpen() {
        let pins = p.pins.map { FolderPin(path: $0.path, name: $0.name, shown: $0.shown ?? "", state: $0.state ?? "ok") }
        let rows = DocBrowse.pinRows(pins, here: "/home/demo/workspace/site")
        #expect(rows.map(\.pin.path) == p.pinRows.map(\.path))
        #expect(rows.map(\.note) == p.pinRows.map(\.note))
        #expect(rows.map(\.opens) == p.pinRows.map(\.opens))
        #expect(rows.map(\.current) == p.pinRows.map(\.current))
        for want in p.pinMatches { #expect(DocBrowse.pinMatches(pins, typed: want.typed).map(\.path) == want.paths, "pins for \(want.typed)") }
    }

    @Test func sizesLinesNotesAndFolders() {
        for want in p.sizes { #expect(DocBrowse.sizeText(want.bytes) == want.text, "\(want.bytes) bytes") }
        for want in p.sources { #expect(DocBrowse.sourceLines(want.text).count == want.lines, "lines of \(want.text.debugDescription)") }
        for want in p.notes { #expect(DocBrowse.noteText(why: want.doc.why ?? "", size: want.doc.size ?? 0, limit: want.doc.limit ?? 0) == want.text) }
        for want in p.parents { #expect(DocBrowse.parent(of: want.path) == want.parent, "parent of \(want.path)") }
        for want in p.folders { #expect(DocBrowse.folder(of: want.doc.path ?? "") == want.folder) }
        for want in p.modes {
            let leader = want.session.leader.map { Leader(dir: $0.dir) }
            #expect(DocBrowse.byTask(leader: leader, stored: want.stored) == (want.mode == "task"), "mode for \(want.stored ?? "nothing stored")")
        }
    }

    @Test func theContentsListKeepsTheThreeHighestLevels() {
        for want in p.contents {
            // The heading lines outside fences and front matter: enough for these cases, the app reads them with its markdown parser.
            var fenced = false
            var levels: [Int] = [], words: [String] = []
            for line in DocBrowse.splitFrontMatter(want.source).body.components(separatedBy: "\n") {
                if line.hasPrefix("```") { fenced.toggle() }
                let hashes = line.prefix(while: { $0 == "#" }).count
                guard !fenced, hashes > 0, hashes < 7 else { continue }
                levels.append(hashes)
                words.append(line.dropFirst(hashes).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: ""))
            }
            #expect(levels.count == want.headings, "\(want.name): headings")
            let list = DocBrowse.contents(levels: levels)
            #expect(list.map(\.indent) == want.list.map(\.indent), "\(want.name): how far in")
            #expect(list.map { words[$0.heading] } == want.list.map(\.text), "\(want.name): entries")
        }
    }

    // MARK: What the generator does not cover (`template.html`)

    @Test func byTaskAlsoListsTheFilesOfTheTaskFoldersAndTakesTheNewerTime() {
        let home = "/home/demo/alpha"
        let plan = DocumentRef(id: "a", name: "plan.md", dir: home + "/data/ship", mtime: 500)
        let report = DocumentRef(id: "b", name: "report.md", dir: home + "/data/ship", mtime: 100)
        let unnamed = DocumentRef(id: "c", name: "notes.md", dir: home + "/data/scout", mtime: 300)
        let elsewhere = DocumentRef(id: "d", name: "x.md", dir: "/tmp", mtime: 900)
        let far = DocumentRef(id: "box.0123456789", name: "far.md", dir: home + "/data/ship", mtime: 900)
        let documents = Dictionary(uniqueKeysWithValues: [plan, report, unnamed, elsewhere, far].map { ($0.id, $0) })
        let named = [DocFiles.Entry(doc: plan, at: 200, order: 0, turn: "t1"), DocFiles.Entry(doc: report, at: 400, order: 1, turn: "t2")]
        let list = DocBrowse.taskDocuments(named: named, documents: documents, leader: Leader(dir: home), machine: nil)
        #expect(list.map(\.id) == ["c", "b", "a"], "oldest first; a file of another machine or outside data/ that nothing named is not added")
        #expect(list.map(\.at) == [300, 400, 500])
        #expect(list.map(\.by) == ["changed", "named", "changed"])
        #expect(list.map(\.order) == [0, 1, 2])
        #expect(list.map(\.turn) == [nil, "t2", "t1"])
        #expect(DocBrowse.taskID(of: far, leader: Leader(dir: home), machine: nil) == nil)
        #expect(DocBrowse.taskID(of: far, leader: Leader(dir: home), machine: "box") == "ship")
    }

    @Test func theGroupsSayTheirTitlesLinesAndPickerWords() {
        let folder = DocBrowse.folderGroups(entries)
        let single = folder.first { $0.loose }
        #expect(single?.title == "Single files" && single?.line == "one file from each of its own folders")
        #expect(single?.pickerTitle == "Single files \u{00B7} \(single?.files.count ?? 0)")
        let tasks = DocBrowse.groupsByTask(entries, leader: leader, machine: nil)
        let ship = tasks.first { $0.key == "ship-catalog" }!
        #expect(ship.title == "Ship the catalog import" && ship.line == "In flight \u{00B7} 2 more not listed" && ship.live)
        #expect(ship.help == "ship-catalog \u{00B7} In flight" && ship.pickerTitle == "Ship the catalog import \u{00B7} ship-catalog")
        let scout = tasks.first { $0.key == "scout-plants" }!
        #expect(scout.line == "not in the backlog" && scout.help == "scout-plants \u{00B7} not in the backlog")
        let other = tasks.last!
        #expect(other.title == "Other files" && other.line == "files in no task folder" && other.taskID.isEmpty && other.loose)
        let brief = ship.files.first { $0.id == "a3" }!
        #expect(DocBrowse.place(brief, in: ship, leader: leader) == "context")
        #expect(DocBrowse.pickerName(brief, in: ship, leader: leader) == "Brief.md \u{00B7} context")
        let loose = other.files.first { $0.id == "d1" }!
        #expect(DocBrowse.place(loose, in: other, leader: leader) == DocFiles.tail("~/workspace/site/docs", max: 28))
        #expect(DocBrowse.pickerName(loose, in: other, leader: leader) == "page.html \u{00B7} ~/workspace/site/docs")
    }

    @Test func theNewestGroupAndTheOneHoldingTheFileStartOpen() {
        let groups = DocBrowse.folderGroups(entries)
        #expect(DocBrowse.opened(groups, current: nil, wide: true) == [groups[0].key])
        #expect(DocBrowse.opened(groups, current: nil, wide: false) == [])
        let last = groups.last!
        #expect(DocBrowse.opened(groups, current: last.files[0].id, wide: true) == [groups[0].key, last.key])
    }

    @Test func theTypeButtonsAreThereOnlyForMoreThanOneType() {
        #expect(DocBrowse.typeButtons([]).isEmpty)
        #expect(DocBrowse.typeButtons([DocFiles.Entry(doc: DocumentRef(id: "a", name: "a.md"))]).isEmpty)
        let buttons = DocBrowse.typeButtons(entries)
        #expect(buttons.map(\.label) == ["All", "Docs", "Pages", "Pictures", "Code", "Text", "Other"])
        #expect(buttons.first?.count == entries.count && buttons.first?.type == nil)
        #expect(DocBrowse.type(of: DocumentRef(id: "a", kind: "something-new")) == .md)
    }

    @Test func theCountLine() {
        let folder = DocBrowse.folderGroups(entries)
        #expect(DocBrowse.countLine(files: entries.count, groups: folder, byTask: false) == "\(entries.count) files in \(folder.count) groups")
        let tasks = DocBrowse.groupsByTask(entries, leader: leader, machine: nil)
        #expect(DocBrowse.countLine(files: entries.count, groups: tasks, byTask: true) == "13 files in 4 tasks, 7 in no task")
    }

    @Test func aTimeIsTheClockTodayAndTheDayBefore() {
        let utc = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_040_000)          // 30 Nov 2026 12:00 UTC
        #expect(DocBrowse.listedTime(1_796_025_900, now: now, timeZone: utc) == "08:05")
        #expect(DocBrowse.listedTime(1_795_939_500, now: now, timeZone: utc) == "29 Nov 08:05")
        #expect(DocBrowse.listedTime(0, now: now, timeZone: utc) == "")
        #expect(DocBrowse.folderFileLine(mtime: 1_796_025_900, size: 2048, now: now, timeZone: utc) == "changed 08:05 \u{00B7} 2 KB")
        #expect(DocBrowse.folderFileLine(mtime: 0, size: 12, now: now, timeZone: utc) == "1 KB")
        #expect(DocBrowse.roundedSize(3 * 1024 * 1024) == "3.0 MB")
    }

    @Test func thePointerOfAMessageAboutAFile() {
        #expect(DocBrowse.filePointer(dir: "~/w", name: "plan.md") == "Re the file ~/w/plan.md: ")
        #expect(DocBrowse.filePointer(dir: "~/w", name: "plan.md", onMachine: " (on box)", section: "Steps", passage: "two\nlines  here")
            == "Re the file ~/w/plan.md (on box), section \"Steps\", the part \"two lines here\": ")
        let machines = [MachineStatus(id: "here", label: "sigma", isSelf: true), MachineStatus(id: "box", label: "the mac")]
        #expect(DocBrowse.onMachine(file: nil, session: nil, machines: machines) == "")
        #expect(DocBrowse.onMachine(file: "box", session: nil, machines: machines) == " (on the mac)")
        #expect(DocBrowse.onMachine(file: nil, session: "box", machines: machines) == " (on sigma)")
        #expect(DocBrowse.onMachine(file: nil, session: "box", machines: []) == " (on the machine that serves this page)")
        #expect(DocBrowse.machine(ofID: "box.0123456789") == "box")
        #expect(DocBrowse.machine(ofID: "0123456789") == nil)
        #expect(DocBrowse.machine(ofID: "box.0123456789\n") == nil)
    }

    @Test func theFoldersMachineChoiceIsThePages() {
        let utc = TimeZone(identifier: "UTC")!
        let machines = [
            MachineStatus(id: "here", label: "sigma", isSelf: true, caps: ["files"]),
            MachineStatus(id: "box", label: "the mac", caps: ["send", "files"]),
            MachineStatus(id: "old", label: "studio", caps: ["send"]),
            MachineStatus(id: "off", label: "mini", status: .down, since: 1_796_025_900, caps: ["files"]),
            MachineStatus(id: "lost", label: "nas", status: .down),
            MachineStatus(id: "behind", label: "tower", status: .needsUpdate),
            MachineStatus(id: "far", label: "laptop", phone: true, caps: ["files"]),
        ]
        let listed = DocBrowse.folderMachines(machines)
        #expect(listed.map(\.id) == ["box", "old", "off", "lost", "behind"])
        #expect(listed.map(DocBrowse.servesFiles) == [true, false, false, false, false])
        #expect(listed.map { DocBrowse.machineChoice($0, timeZone: utc) } == [
            "the mac",
            "studio \u{00B7} studio's copy of the node is older than this one and cannot open its files yet: copy it again",
            "mini \u{00B7} not reachable since 08:05",
            "nas \u{00B7} not reachable",
            "tower \u{00B7} tower needs an update before its files can be opened from here",
        ])
    }

    @Test func aLineNumberIsRightAlignedAndReadsLeftToRight() {
        #expect(DocBrowse.numberCell(7, of: 120) == "\u{200E}  7")
        #expect(DocBrowse.numberCell(120, of: 120) == "\u{200E}120")
    }

    @Test func aGoneFileSaysWhereItWasLookedFor() {
        #expect(DocBrowse.goneNote(code: "secret", message: "No.", mention: "a.png", path: "/w/a.png") == "No.")
        #expect(DocBrowse.goneNote(code: "error", message: "", mention: "", path: "") == "The file could not be opened.")
        #expect(DocBrowse.goneNote(code: "gone", message: "That file is gone.", mention: "a.png", path: "/w/a.png")
            == "That file is gone. This conversation named it as \"a.png\", and the reader looked for it at /w/a.png: nothing is there now. If it is only on a branch of a repository that is not checked out here, check that branch out, or open the file where it lives.")
        #expect(DocBrowse.goneNote(code: "gone", message: "That file is gone.", mention: "", path: "").hasPrefix("That file is gone. This conversation named it: nothing is there now."))
    }

    @Test func aDocumentsFrontMatterIsSetApart() {
        let split = DocBrowse.splitFrontMatter("---\ntitle: x\n---\n# Plan")
        #expect(split.front == "title: x" && split.body == "# Plan")
        #expect(DocBrowse.splitFrontMatter("--- not one\n# Plan").front == nil)
        #expect(DocBrowse.splitFrontMatter("---\nnever closed").front == nil)
        #expect(DocBrowse.metaLine(dir: "~/a/b/c/d", name: "f.md", changed: "08:05") == "\u{2026}/b/c/d/f.md \u{00B7} changed 08:05")
        #expect(DocBrowse.metaLine(dir: "~/.", name: "f.md", changed: "") == "~/f.md")
    }

    @Test func theReadersRepliesAreReadAndARefusalThrowsItsWords() throws {
        let data = { (s: String) in Data(s.utf8) }
        let listing = try DocumentReplies.listing(data(#"{"status":"ok","path":"/h/site","shown":"~/site","name":"site","parent":"/h","parent_name":"h","entries":[{"name":"docs","kind":"dir","size":0,"mtime":2},{"name":"a.md","kind":"md","size":"12","mtime":9},{"kind":"md"},7],"truncated":false}"#))
        #expect(listing.entries.map(\.name) == ["docs", "a.md"] && listing.folders == 1 && listing.files == 1 && listing.entries[1].size == 12)
        #expect(try DocumentReplies.listing(data(#"{"status":"ok","path":"/","parent":null,"parent_name":null,"entries":[]}"#)).parent == "")
        let pins = try DocumentReplies.pins(data(#"{"status":"ok","rev":3,"pins":[{"path":"/h/a","name":"a","shown":"~/a","state":"gone"},{"path":"/h/b","machine":"box"}]}"#))
        #expect(pins.rev == 3 && pins.pins.map(\.name) == ["a", "b"] && pins.pins.map(\.machine) == [nil, "box"])
        let opened = try DocumentReplies.openedFile(data(#"{"status":"ok","id":"0123456789","name":"k","path":"/h/k","dir":"~","size":3,"mtime":4,"kind":"note","why":"secret"}"#))
        #expect(opened.kind == "note" && opened.why == "secret")
        let note = try DocumentReplies.contents(data(#"{"status":"ok","name":"big.log","size":5,"mtime":1,"kind":"note","why":"big","limit":4}"#), markdown: false)
        #expect(note.kind == "note" && note.why == "big" && note.limit == 4)
        #expect(try DocumentReplies.contents(data(##"{"status":"ok","text":"# Hi","name":"a.md","size":4,"mtime":1}"##), markdown: true).text == "# Hi")
        let address = try DocumentReplies.address(data(#"{"status":"ok","url":"/api/transcript-reader/html/-AbCdEfGhIjKlMnOpQrStU/my%20page.html","name":"my page.html","size":1,"mtime":2}"#))
        #expect(address.path.hasSuffix("/my%20page.html"))
        #expect(throws: DocumentRefusal(code: "gone", message: "That file is gone.")) {
            try DocumentReplies.contents(data(#"{"status":"error","code":"gone","message":"That file is gone."}"#), markdown: true)
        }
        #expect(throws: DocumentRefusal(code: "error", message: "")) { try DocumentReplies.address(data(#"{"status":"ok","url":"https://example.com/x"}"#)) }
        for bad in ["/api/transcript-reader/html/key/a.html", "/api/transcript-reader/html/0123456789abcdef/..", "/api/transcript-reader/html/0123456789abcdef/%2e%2E",
                    "/api/transcript-reader/html/0123456789abcdef/a%2Fb", "/api/transcript-reader/html/0123456789abcdef/a/b", "/api/transcript-reader/html/0123456789abcdef/a?x=1",
                    "//other/api/transcript-reader/html/0123456789abcdef/a", "/api/transcript-reader/html/0123456789abcdef/a\n"] {
            #expect(!FileAddress.valid(bad), "\(bad.debugDescription)")
        }
        #expect(DocumentRequest.find(path: "/h", query: "plan", machine: "box").body == ["path": "/h", "q": "plan", "machine": "box"])
        #expect(DocumentRequest.changePin(add: false, path: "/h", machine: nil).body == ["op": "remove", "path": "/h"])
        #expect(DocumentRequest.pins.body == nil && !DocumentRequest.pins.writes && DocumentRequest.changePin(add: true, path: "/h", machine: nil).writes)
    }
}
