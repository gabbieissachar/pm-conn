import Testing
import Foundation
@testable import ConnReader

/// Slice D5's pure rules: the page's own (`setup/transcript-reader/docfiles.test.js`, ported case for case where the native list has the same
/// function) and what the native reader adds (which files get a chip, the entries from turns, the system's opener).
@Suite("Native reader: the files a conversation names") struct DocFilesTests {
    /// Entries oldest-named first; each document has a name, a folder, a time and a kind (markdown has none), as the page's test world does.
    func world(_ specs: [(String, String, Double?, String?)]) -> [DocFiles.Entry] {
        specs.enumerated().map { i, s in
            DocFiles.Entry(doc: DocumentRef(id: "d\(i)", name: s.0, dir: s.1, kind: s.3 ?? ""), at: s.2 ?? 0, order: i)
        }
    }
    func names(_ list: [DocFiles.Entry]) -> [String] { list.map(\.doc.name) }

    // MARK: The page's cases

    @Test func aFolderIsNamedByItsOwnLastPartAndABlandOneKeepsItsParent() {
        #expect(DocFiles.title("~/workspace/base/handoffs") == "base/handoffs")
        #expect(DocFiles.title("~/workspace/base/release-1-screens") == "release-1-screens")
        #expect(DocFiles.title("~/context") == "context", "nothing above it to add")
        #expect(DocFiles.title("~") == "~")
        #expect(DocFiles.title("~/.") == "~", "a file directly in the home folder is shown as ~/.")
        #expect(DocFiles.title("/tmp/sketches") == "sketches")
        #expect(DocFiles.title("/") == "/")
    }

    @Test func theFoldersAboveATitleAreClippedFromTheLeft() {
        #expect(DocFiles.above("~/workspace/base/handoffs", max: 40) == "~/workspace")
        #expect(DocFiles.above("~/workspace/base/release-1-screens", max: 40) == "~/workspace/base")
        #expect(DocFiles.above("/tmp/a/b", max: 40) == "/tmp/a")
        #expect(DocFiles.above("~/aaaa/bbbb/cccc/dddd/eeee", max: 12) == "\u{2026}b/cccc/dddd", "the end is kept, with an ellipsis where it was cut")
        #expect(DocFiles.above("~/.treehouse/firstmate-0b1c2d/2/firstmate/data/x", max: 60) == "~/\u{2026}/firstmate/data", "a worktree prefix is shortened")
        #expect(DocFiles.tail("~/.treehouse/firstmate-0b1c2d/2/firstmate/data/x", max: 60) == "~/\u{2026}/firstmate/data/x")
        #expect(DocFiles.tail("~/a/b", max: 44) == "~/a/b")
        #expect(DocFiles.tail("~/aaaa/bbbb/cccc", max: 8).count == 8)
        #expect(DocFiles.tail("~/aaaa/bbbb/cccc", max: 8).hasPrefix("\u{2026}"))
    }

    @Test func aFolderWithTwoFilesIsAGroupNewestFirstAndLoneFilesShareOneLastGroup() {
        let e = world([("a.md", "~/x/alpha", 10, nil), ("b.md", "~/x/beta", 20, nil), ("c.md", "~/x/alpha", 30, nil), ("d.md", "~/x/gamma", 40, nil), ("e.md", "~/x/beta", 50, nil), ("f.md", "~/x/beta", 15, nil)])
        let g = DocFiles.groups(e)
        #expect(g.map(\.key) == ["~/x/beta", "~/x/alpha", DocFiles.single], "newest group first, the single files last")
        #expect(names(g[0].files) == ["e.md", "b.md", "f.md"], "each group newest named first")
        #expect(names(g[1].files) == ["c.md", "a.md"])
        #expect(names(g[2].files) == ["d.md"])
        #expect(g[0].at == 50 && g[2].single && !g[0].single && g[2].dir == nil)
    }

    @Test func everyFileAppearsOnceAndAConversationOfLoneFilesIsOneGroup() {
        let e = world([("a.md", "~/p", 0, nil), ("b.md", "~/q", 1, nil), ("c.md", "~/r", 2, nil)])
        let g = DocFiles.groups(e)
        #expect(g.count == 1 && g[0].single)
        #expect(names(g[0].files) == ["c.md", "b.md", "a.md"])
        #expect(DocFiles.groups([]).isEmpty)
    }

    @Test func filesNamedAtTheSameTimeKeepTheLaterNamedFirstAndAMissingTimeIsTheOldest() {
        let g = DocFiles.groups(world([("a.md", "~/x", 5, nil), ("b.md", "~/x", 5, nil), ("c.md", "~/x", nil, nil)]))
        #expect(names(g[0].files) == ["b.md", "a.md", "c.md"])
    }

    @Test func narrowingIsAWordOrATypeNotAnEmptyQueryOrAll() {
        #expect(!DocBrowse.narrowing(query: "", type: nil))
        #expect(!DocBrowse.narrowing(query: "   ", type: nil))
        #expect(DocBrowse.narrowing(query: "prd", type: nil))
        #expect(DocBrowse.narrowing(query: "", type: .image))
    }

    @Test func aChipsKindTextIsMarkdownCodeAndTextAndNothingElseIsOpened() {
        let kinds = ["": DocKind.text, "md": .text, "code": .text, "text": .text, "html": .html, "image": .image]
        for (k, want) in kinds { #expect(DocFiles.kind(of: DocumentRef(id: "x", kind: k)) == want, "kind \(k)") }
        for k in ["note", "something-new", "HTML", "binary", "secret"] { #expect(DocFiles.kind(of: DocumentRef(id: "x", kind: k)) == nil, "kind \(k)") }
    }

    @Test func marksAreWhereTheWordsAreMergedInOrderOverTheOriginalLetters() {
        #expect(DocFiles.marks("Release-1 PRD.md", query: "prd") == [10..<13])
        #expect(DocFiles.marks("abcabc", query: "abc") == [0..<6], "touching hits are one mark")
        #expect(DocFiles.marks("release notes", query: "notes release") == [0..<7, 8..<13])
        #expect(DocFiles.marks("aaaa", query: "aa aaa") == [0..<4], "overlapping hits are one mark")
        #expect(DocFiles.marks("nothing here", query: "zzz").isEmpty)
        #expect(DocFiles.marks("anything", query: "").isEmpty)
        #expect(DocFiles.marks("\u{0130}stanbul.md", query: "md").isEmpty, "a letter that lowers to two characters moves the offsets: no marks rather than wrong ones")
    }

    // MARK: What the native reader adds

    @Test func aFileIsOfferedAsAChipOnlyWhenTheAppOpensItAndItsIdFitsALink() {
        func doc(_ id: String, _ kind: String = "") -> DocumentRef { DocumentRef(id: id, name: id + ".md", kind: kind) }
        let c = DocFiles.chips([doc("a1"), doc("b2", "html"), doc("c3", "image"), doc("n4", "note"), doc("u5", "odd"), doc("bad id"), doc("a1"), doc("")])
        #expect(c.shown.map(\.id) == ["a1", "b2", "c3"], "builder order, a note and an unknown kind and an id no link carries are left out, a repeat is one chip")
        #expect(c.more == 0)
        #expect(DocFiles.chips([]).isEmpty && DocFiles.chips([doc("n", "note")]).isEmpty)
        let many = DocFiles.chips((0..<11).map { doc("f\($0)") })
        #expect(many.shown.count == 8 && many.shown.last?.id == "f7" && many.more == 3)
        #expect(DocFiles.chips((0..<8).map { doc("f\($0)") }).more == 0, "exactly the limit says nothing more")
        #expect(DocFiles.mark(.text) == "\u{25A4}" && DocFiles.mark(.html) == "\u{25E7}" && DocFiles.mark(.image) == "\u{25A3}")
        // The ids the builder writes (ten hex characters) always fit.
        #expect(DocFiles.chips([doc("0123456789")]).shown.count == 1 && ReaderAction.validTurnArg("0123456789abcdef0123456789abcdef"))
    }

    @Test func aNameIsCleanedAndCutInTheMiddleSoItsEndingStays() {
        #expect(DocFiles.displayName(DocumentRef(id: "a", name: "plan.md")) == "plan.md")
        #expect(DocFiles.displayName(DocumentRef(id: "a", name: "my plan v2.md", path: "/w/other.md")) == "my plan v2.md", "a name with spaces is kept")
        #expect(DocFiles.displayName(DocumentRef(id: "a", name: "", path: "/w/notes/plan.md")) == "plan.md", "no name: the last part of the path")
        #expect(DocFiles.displayName(DocumentRef(id: "a", name: "  ", path: "")) == "file", "no name and no path")
        #expect(DocFiles.displayName(DocumentRef(id: "a", name: "a\nb\u{202E}c\td.md")) == "a b c d.md", "a line break, a direction override and a tab are spaces")
        let long = DocFiles.displayName(DocumentRef(id: "a", name: String(repeating: "x", count: 80) + ".md"), max: 48)
        #expect(long.count == 48 && long.hasSuffix(".md") && long.contains("\u{2026}"), "\(long)")
        #expect(DocFiles.displayName(DocumentRef(id: "a", name: "short.md"), max: 48) == "short.md")
    }

    @Test func theListHoldsTheFilesTheMessagesAndRepliesNameInTheOrderThePageGives() {
        func d(_ id: String, _ kind: String = "") -> DocumentRef { DocumentRef(id: id, name: id, dir: "/w", kind: kind) }
        let turns = [
            Turn(uid: "t0", at: 100, replyAt: 160, documents: [d("a"), d("b")]),
            Turn(uid: "t1", at: 200, replyAt: 0, documents: [d("a"), d("n", "note")], inputDocuments: [d("c", "image")]),
            Turn(uid: "t2", at: 300, replyAt: 360, documents: [d("e", "html"), d("u", "odd")]),
        ]
        let e = DocFiles.entries(from: turns)
        // The message's files come before the reply's, a file named again moves to its newest place with that turn's time, and a reply with no time takes the turn's.
        #expect(e.map(\.id) == ["b", "c", "a", "n", "e", "u"])
        #expect(e.map(\.at) == [160, 200, 200, 200, 360, 360])
        #expect(e.map(\.order) == [0, 1, 2, 3, 4, 5])
        #expect(DocFiles.entries(from: []).isEmpty)
        #expect(DocFiles.entries(from: [Turn(uid: "x")]).isEmpty)
    }

    @Test func aListOfTwoThousandFilesIsMadeQuickly() {
        let docs = (0..<2000).map { DocumentRef(id: "d\($0)", name: "file\($0).md", dir: "/w/folder\($0 % 40)") }
        let start = Date()
        let e = DocFiles.entries(from: [Turn(uid: "t", at: 1, replyAt: 2, documents: docs)])
        let groups = DocFiles.groups(e)
        let found = DocBrowse.find(e, query: "file19 folder3", type: nil)
        #expect(e.count == 2000 && groups.count == 40)
        #expect(!found.isEmpty && Date().timeIntervalSince(start) < 2)
    }

    @Test func theSystemOpensAPageOrAPictureOnlyByANameThatFitsItsKind() {
        #expect(DocFiles.systemOpens(path: "/w/site/index.html", kind: .html) && DocFiles.systemOpens(path: "/w/a.HTM", kind: .html))
        #expect(!DocFiles.systemOpens(path: "/w/run.command", kind: .html) && !DocFiles.systemOpens(path: "/w/index", kind: .html) && !DocFiles.systemOpens(path: "/w/shot.png", kind: .html))
        for ext in ["png", "jpg", "jpeg", "gif", "webp", "svg", "PNG"] { #expect(DocFiles.systemOpens(path: "/w/shot.\(ext)", kind: .image), "\(ext)") }
        for bad in ["/w/tool.app", "/w/run.sh", "/w/x.png.command", "/w/png", "/w/index.html"] { #expect(!DocFiles.systemOpens(path: bad, kind: .image), "\(bad)") }
        #expect(!DocFiles.systemOpens(path: "/w/plan.md", kind: .text), "a text file is the Editor's, never the system's")
    }
}
