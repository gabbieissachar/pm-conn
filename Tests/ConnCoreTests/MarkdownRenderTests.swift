import Testing
import Foundation
@testable import ConnCore

/// The renderer the app runs, loaded from the repository's own files (the vendored markdown-it and Conn's rules).
enum MarkdownFixtures {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let renderer: MarkdownRenderer = {
        let lib = repo.appendingPathComponent("setup/transcript-reader/prototype/vendor/markdown-it.min.js")
        let view = repo.appendingPathComponent("Resources/markdown/markdown-view.js")
        return try! MarkdownRenderer(markdownIt: String(contentsOf: lib, encoding: .utf8), view: String(contentsOf: view, encoding: .utf8))
    }()
    static func render(_ text: String, token: String = "tok") throws -> RenderedMarkdown { try renderer.render(text, token: token) }
}

@Suite("Markdown renderer: headings and structure") struct MarkdownHeadingTests {
    @Test func everyHeadingIsListedWithItsLevelIdAndLine() throws {
        let r = try MarkdownFixtures.render("# Title\n\nText\n\n## Section *one*\n\n### Deep `code`\n\nSetext\n------\n")
        #expect(r.headings.map(\.id) == ["title", "section-one", "deep-code", "setext"])
        #expect(r.headings.map(\.level) == [1, 2, 3, 2])
        #expect(r.headings.map(\.text) == ["Title", "Section one", "Deep code", "Setext"])
        #expect(r.headings.map(\.line) == [0, 4, 6, 8])
        #expect(r.html.contains(#"<h1 data-line="0" id="title">Title</h1>"#))
    }

    @Test func repeatedHeadingsGetGitHubsSuffixesAndNeverShareAnId() throws {
        let r = try MarkdownFixtures.render("## Notes\n## Notes\n## Notes\n## Notes-1\n## notes")
        #expect(r.headings.map(\.id) == ["notes", "notes-1", "notes-2", "notes-1-1", "notes-3"])
        #expect(Set(r.headings.map(\.id)).count == r.headings.count)
    }

    @Test func idsFollowGitHubsRuleForPunctuationAndOtherAlphabets() throws {
        let r = try MarkdownFixtures.render("# Café & Crème!\n# 日本語 の見出し\n# What's new in v2.0?\n# ###\n# 🚀 Launch\n# Under_score and-hyphen")
        #expect(r.headings.map(\.id) == ["café--crème", "日本語-の見出し", "whats-new-in-v20", "section", "-launch", "under_score-and-hyphen"])
    }

    @Test func aHeadingsTextIsPlainWordsWhateverItsMarkup() throws {
        let r = try MarkdownFixtures.render("## A **bold** and *em* and ~~gone~~ [link](https://x.example/y) with ![alt text](a.png) and `x < y` <b>tag</b>")
        #expect(r.headings.first?.text == "A bold and em and gone link with alt text and x < y <b>tag</b>")
    }

    @Test func frontMatterIsKeptApartAndLineNumbersStayTheFilesOwn() throws {
        let r = try MarkdownFixtures.render("---\ntitle: Plan\nstatus: draft\n---\n\n# Heading\n\ntext\n")
        #expect(r.frontMatterLines == 4)
        #expect(r.headings == [MarkdownHeading(id: "heading", level: 1, text: "Heading", line: 5)])
        #expect(r.html.hasPrefix(#"<details class="md-front" open"#))
        #expect(r.html.contains("title: Plan\nstatus: draft"))
    }

    @Test func aFileThatOpensWithARuleIsNotFrontMatter() throws {
        for text in ["---\nJust a sentence after a rule.\n\n---\n\n# H", "---\n\n---\n# H", "---\n- item: one\n---\n# H"] {
            let r = try MarkdownFixtures.render(text)
            #expect(r.frontMatterLines == 0, "\(text.debugDescription)")
            #expect(r.headings.map(\.id) == ["h"])
        }
    }

    @Test func aLongFrontMatterStartsFolded() throws {
        let many = (1...30).map { "key\($0): value" }.joined(separator: "\n")
        let r = try MarkdownFixtures.render("---\n\(many)\n---\n# H")
        #expect(r.html.hasPrefix(#"<details class="md-front" data-line="0">"#))
    }

    @Test func windowsLineEndingsGiveTheSamePage() throws {
        let lf = "# A\n\ntext one\ntext two\n\n- x\n- y\n\n## B\n"
        let a = try MarkdownFixtures.render(lf), b = try MarkdownFixtures.render(lf.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(a == b)
    }

    @Test func anEmptyFileIsAnEmptyPage() throws {
        let r = try MarkdownFixtures.render("")
        #expect(r.html.isEmpty && r.headings.isEmpty && !r.truncated)
    }

    @Test func topLevelBlocksCarryTheirLine() throws {
        let r = try MarkdownFixtures.render("para one\n\npara two\n\n- a\n- b\n\n> quote\n\n---\n")
        for line in [0, 2, 4, 7, 9] { #expect(r.html.contains(#"data-line="\#(line)""#), "line \(line)") }
    }
}

@Suite("Markdown renderer: content") struct MarkdownContentTests {
    @Test func aTableKeepsItsAlignmentAndAnEscapedPipeInACell() throws {
        let r = try MarkdownFixtures.render("| Left | Mid | Right |\n|:--|:-:|--:|\n| a \\| b | `x\\|y` | 3 |\n")
        #expect(r.html.contains(#"<div class="md-table""#))
        #expect(r.html.contains(#"<th class="a-left">Left</th>"#) && r.html.contains(#"<th class="a-center">Mid</th>"#) && r.html.contains(#"<th class="a-right">Right</th>"#))
        #expect(r.html.contains(#"<td class="a-left">a | b</td>"#) && r.html.contains("<code>x|y</code>"))
        #expect(!r.html.contains("style="))
    }

    @Test func aCodeBlockKeepsItsTextExactlyAndEscapesIt() throws {
        let r = try MarkdownFixtures.render("```swift\nlet s = \"<script>alert(1)</script>\"  // two  spaces\n\n\tindented\n```\n")
        #expect(r.html.contains(#"<span class="md-code-lang">swift</span>"#))
        #expect(r.html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(r.html.contains("  // two  spaces\n\n\tindented</code></pre>"))
        #expect(r.html.contains(#"class="md-copy""#))
        #expect(!r.html.contains("<script"))
    }

    @Test func anIndentedCodeBlockAndAnInfoStringWithJunkAreDrawnAsCode() throws {
        let r = try MarkdownFixtures.render("    indented <b>code</b>\n\n```{.python #id}\nx\n```\n")
        #expect(r.html.contains("indented &lt;b&gt;code&lt;/b&gt;"))
        #expect(r.html.contains(#"<span class="md-code-lang"></span>"#))
    }

    @Test func aFenceThatBeginsWithABlankLineKeepsIt() throws {
        let r = try MarkdownFixtures.render("```\n\nafter blank\n```\n")
        #expect(r.html.contains("<code>\n\nafter blank</code>"))
    }

    @Test func taskItemsBecomeDisabledCheckboxes() throws {
        let r = try MarkdownFixtures.render("- [ ] open\n- [x] closed\n- [X] also closed\n- plain\n")
        #expect(r.html.components(separatedBy: #"type="checkbox""#).count - 1 == 3)
        #expect(r.html.components(separatedBy: " checked>").count - 1 == 2)
        #expect(r.html.contains(#"class="md-tasks""#))
        #expect(r.html.contains("disabled"))
    }

    @Test func rawHTMLIsNeverPassedOn() throws {
        let hostile = """
        <script>alert(1)</script>

        <img src=x onerror=alert(2)>

        <a href="javascript:alert(3)" onclick="x()">click</a> <iframe src="https://evil.example"></iframe> <style>body{display:none}</style>

        <div onmouseover="alert(4)">block</div>

        text <svg onload=alert(5)> <object data=x></object> <form action="https://evil.example"><input name=a></form>
        """
        let r = try MarkdownFixtures.render(hostile)
        for needle in ["<script", "<iframe", "<style", "<svg", "<object", "<form", "<input name", "<div onmouseover", "onerror=alert", "<a href=\"javascript"] {
            #expect(!r.html.contains(needle), "\(needle) in the page")
        }
        #expect(r.html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(r.html.contains("&lt;iframe"))
    }

    @Test func aBreakTagIsABreakAndACommentIsNothing() throws {
        let r = try MarkdownFixtures.render("a<br>b<br/>c <!-- gone --> d\n\n<!-- a whole\nblock comment -->\n\n| x |\n|---|\n| one<br>two |\n")
        #expect(r.html.contains("a<br>b<br>c  d"))
        #expect(r.html.contains("one<br>two"))
        #expect(!r.html.contains("gone") && !r.html.contains("block comment"))
    }

    @Test func linksAreClassifiedAndOnlySafeOnesAreFollowed() throws {
        let r = try MarkdownFixtures.render("""
        [web](https://example.com/a?b=c#d) [plain http](http://example.com) [mail](mailto:a@example.com) [anchor](#Some-Notes)
        [rel](./docs/other.md#part) [spaced](<my notes/a b.md>) [pct](notes%20x.md) [abs](/Users/me/a.md) [file](file:///tmp/a.md)
        [js](javascript:alert(1)) [data](data:text/html,<b>x</b>) [vb](vbscript:x) [odd](slack://open) [proto](//evil.example/x) [nohost](https://) [empty]()
        """)
        func has(_ s: String) -> Bool { r.html.contains(s) }
        #expect(has(#"<a href="https://example.com/a?b=c#d" data-kind="web""#) && has(#"<a href="http://example.com" data-kind="web""#))
        #expect(has(#"data-kind="mail""#))
        #expect(has(##"href="#Some-Notes" data-kind="anchor" data-frag="Some-Notes""##))
        #expect(has(#"data-kind="file" data-path="./docs/other.md" data-frag="part""#))
        #expect(has(#"data-path="my notes/a b.md""#) && has(#"data-path="notes x.md""#) && has(#"data-path="/Users/me/a.md""#) && has(#"data-path="/tmp/a.md""#))
        for dead in ["javascript:alert(1)", "data:text/html", "vbscript:x", "slack://open", "//evil.example/x", "https://"] {
            #expect(!has("href=\"\(dead)\""), "\(dead) became a link")
            #expect(has(#"<span class="md-dead" title="\#(dead)"#), "\(dead) is not marked dead")
        }
        #expect(!has("href=\"javascript"))
    }

    @Test func aBareAddressBecomesALinkButBareNamesDoNot() throws {
        let r = try MarkdownFixtures.render("see https://example.org/x and notes.md and a.b and www.example.com")
        #expect(r.html.contains(#"<a href="https://example.org/x" data-kind="web""#))
        #expect(r.html.components(separatedBy: "<a ").count - 1 == 1)
    }

    @Test func aLocalImageIsServedByConnsSchemeNeverByItsPath() throws {
        let r = try MarkdownFixtures.render("![shot](images/a.png \"Caption\") ![abs](/Users/me/b.PNG) ![sp](<my pics/c d.png>)", token: "t9")
        #expect(r.html.contains(#"src="conn-doc://t9/file?p=images%2Fa.png""#))
        #expect(r.html.contains(#"src="conn-doc://t9/file?p=%2FUsers%2Fme%2Fb.PNG""#))
        #expect(r.html.contains(#"src="conn-doc://t9/file?p=my%20pics%2Fc%20d.png""#))
        #expect(r.html.contains(#"title="Caption""#) && r.html.contains(#"loading="lazy""#))
        #expect(!r.html.contains(#"src="images"#) && !r.html.contains(#"src="/Users"#))
    }

    @Test func aRemoteImageIsAPlaceholderWithItsHostAndNothingToFetch() throws {
        let r = try MarkdownFixtures.render("![a chart](https://tracker.example.net/p.gif?u=1) and <img src=\"http://cdn.example.org/x.png\" width=\"300\">", token: "t1")
        #expect(r.html.components(separatedBy: #"class="md-remote""#).count - 1 == 2)
        #expect(r.html.contains("Remote image from tracker.example.net: a chart") && r.html.contains("Remote image from cdn.example.org"))
        #expect(r.html.contains(#"data-url="https://tracker.example.net/p.gif?u=1""#))
        // No element the page would fetch: no src or srcset at all on a remote image, and no <img> for it.
        #expect(!r.html.contains("<img"))
        #expect(!r.html.contains(#" src="http"#) && !r.html.contains("srcset"))
    }

    @Test func aRemoteImageAddressWithCredentialsShowsOnlyItsHost() throws {
        let r = try MarkdownFixtures.render("![x](https://user:secret@host.example/p.png)")
        #expect(r.html.contains("Remote image from host.example"))
        #expect(!r.html.contains("Remote image from user"))
    }

    @Test func anInlineDataImageIsDrawnAndOtherDataAndScriptAddressesAreWords() throws {
        let r = try MarkdownFixtures.render("![dot](data:image/png;base64,iVBORw0KGgo=) ![svg](data:image/svg+xml;base64,PHN2Zz4=) ![js](javascript:alert(1)) ![html](data:text/html;base64,PGI+)")
        #expect(r.html.contains(#"<img class="md-img" src="data:image/png;base64,iVBORw0KGgo=" alt="dot">"#))
        #expect(r.html.components(separatedBy: "<img").count - 1 == 1)
        #expect(r.html.components(separatedBy: #"class="md-dead""#).count - 1 == 3)
    }

    @Test func anImageInsideALinkKeepsBoth() throws {
        let r = try MarkdownFixtures.render("[![logo](logo.png)](https://example.com)")
        #expect(r.html.contains(#"<a href="https://example.com" data-kind="web""#) && r.html.contains("<img"))
    }

    @Test func attributeValuesCannotBreakOut() throws {
        let r = try MarkdownFixtures.render("[x](https://e.example/\"onmouseover=\"alert(1))\n\n![a\"><script>x</script>](p.png \"t\"><b>\")\n\n[y](<a\"b.md>)")
        #expect(!r.html.contains("<script") && !r.html.contains("\"onmouseover"))
        #expect(!r.html.contains("<b>"))
    }

    @Test func listsQuotesNestingAndEmphasisAreDrawnAsMarkdown() throws {
        let r = try MarkdownFixtures.render("1. one\n   - nested **bold**\n2. two\n\n> quoted *text*\n\n~~old~~ `inline`\n\n***\n")
        for piece in ["<ol", "<ul", "<strong>bold</strong>", "<blockquote", "<em>text</em>", "<s>old</s>", "<code>inline</code>", "<hr"] { #expect(r.html.contains(piece), "\(piece)") }
    }
}

@Suite("Markdown renderer: long and hostile files") struct MarkdownLoadTests {
    @Test func aLongReportIsDrawnWhole() throws {
        var text = "# Report\n\n"
        for i in 1...600 {
            text += "## Section \(i)\n\n| Id | Finding | Evidence |\n|---|---|---|\n| W\(i) | A finding with `code` and a [link](https://example.com/\(i)) | `file.py:\(i)` |\n\n"
            text += "Paragraph \(i) with enough words to wrap across a line or two when it is drawn in a narrow column of the page.\n\n```sh\necho \(i)\n```\n\n"
        }
        let start = Date()
        let r = try MarkdownFixtures.render(text)
        #expect(Date().timeIntervalSince(start) < testPatience / 2)      // drawn at all, not forever: 8 seconds failed at a load of 60, and a slowdown that matters is minutes
        #expect(r.headings.count == 601 && r.headings.last?.id == "section-600" && !r.truncated)
        #expect(r.html.components(separatedBy: "<table>").count - 1 == 600)
    }

    @Test func aFileOverTheLimitIsDrawnUpToItsLastWholeLineAndSaysSo() throws {
        let line = String(repeating: "word ", count: 20) + "\n"
        let text = "# Head\n\n" + String(repeating: line, count: (MarkdownRenderer.maxRenderBytes / line.utf8.count) + 500)
        let r = try MarkdownFixtures.render(text)
        #expect(r.truncated && r.headings.first?.id == "head")
        #expect(r.html.utf8.count < MarkdownRenderer.maxRenderBytes * 2)
    }

    @Test func theCutNeverSplitsACharacter() {
        let s = String(repeating: "é", count: 10)       // 2 bytes each
        #expect(MarkdownRenderer.prefix(s, bytes: 9) == String(repeating: "é", count: 4))
        #expect(MarkdownRenderer.prefix("ab\ncd\nef", bytes: 6) == "ab\ncd")
    }

    @Test func hostileShapesFinishAndDoNotCrash() throws {
        let shapes: [String] = [
            String(repeating: "[", count: 5000) + "x" + String(repeating: "](a)", count: 5000),
            String(repeating: "*", count: 100_000),
            String(repeating: "> ", count: 3000) + "deep",
            String(repeating: "- ", count: 3000) + "deep",
            String(repeating: "a", count: 600_000),
            String(repeating: "| a ", count: 20_000) + "|\n|" + String(repeating: "-|", count: 20_000),
            "<" + String(repeating: "a", count: 50_000),
            String(repeating: "`", count: 50_001) + "x",
            "\u{0}\u{1}\u{2} nul and controls \u{202E} bidi",
        ]
        for s in shapes {
            let start = Date()
            _ = try MarkdownFixtures.render(s)
            #expect(Date().timeIntervalSince(start) < testPatience, "\(s.prefix(20)) took too long")      // it finishes: 15 seconds failed at a load of 60 (19.8), a hang is minutes
        }
    }

    @Test func callsFromSeveralThreadsTakeTurns() async throws {
        let ok = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<8 { group.addTask { (try? MarkdownFixtures.render("# T\(i)\n\ntext", token: "k\(i)").headings.first?.id) == "t\(i)" } }
            return await group.reduce(true) { $0 && $1 }
        }
        #expect(ok)
    }

    @Test func missingScriptsAreAClearError() {
        #expect(throws: MarkdownRenderError.self) { try MarkdownRenderer(directory: URL(fileURLWithPath: "/nonexistent-folder")) }
        #expect(throws: MarkdownRenderError.self) { try MarkdownRenderer(markdownIt: "", view: "") }
        #expect(throws: MarkdownRenderError.self) { try MarkdownRenderer(markdownIt: "throw new Error('x')", view: "") }
    }
}

@Suite("Markdown view rules") struct MarkdownLinkRuleTests {
    private let doc = URL(fileURLWithPath: "/work/reports/q4/")

    @Test func relativePathsStartFromTheDocumentsFolder() {
        #expect(MarkdownLinks.resolve(path: "other.md", documentDirectory: doc)?.path == "/work/reports/q4/other.md")
        #expect(MarkdownLinks.resolve(path: "./img/a.png", documentDirectory: doc)?.path == "/work/reports/q4/img/a.png")
        #expect(MarkdownLinks.resolve(path: "../shared/x.md", documentDirectory: doc)?.path == "/work/reports/shared/x.md")
        #expect(MarkdownLinks.resolve(path: "/abs/y.md", documentDirectory: doc)?.path == "/abs/y.md")
        #expect(MarkdownLinks.resolve(path: "/abs/../z.md", documentDirectory: nil)?.path == "/z.md")
        #expect(MarkdownLinks.resolve(path: "~/n.md", documentDirectory: doc)?.path == NSHomeDirectory() + "/n.md")
    }

    @Test func aRelativePathOfAnUnsavedFileAndAControlCharacterAreRefused() {
        #expect(MarkdownLinks.resolve(path: "a.md", documentDirectory: nil) == nil)
        #expect(MarkdownLinks.resolve(path: "", documentDirectory: doc) == nil)
        #expect(MarkdownLinks.resolve(path: "a\u{0}.md", documentDirectory: doc) == nil)
        #expect(MarkdownLinks.resolve(path: "a\n.md", documentDirectory: doc) == nil)
    }

    @Test func onlyPictureFilesAreServedToThePage() throws {
        let root = try scratchFolder(["a.png", "b.SVG", "notes.md", "secret.txt", "deep/c.jpeg", "dir.png/inner.txt"])
        func real(_ p: String) -> URL { root.appendingPathComponent(p).resolvingSymlinksInPath() }
        func verdict(_ p: String, size: Int = 10) -> MarkdownLinks.ImageVerdict { MarkdownLinks.localImage(path: p, documentDirectory: root, size: { _ in size }) }
        #expect(verdict("a.png") == .serve(real("a.png"), mimeType: "image/png"))
        #expect(verdict("b.SVG") == .serve(real("b.SVG"), mimeType: "image/svg+xml"))
        #expect(verdict("deep/c.jpeg") == .serve(real("deep/c.jpeg"), mimeType: "image/jpeg"))
        #expect(verdict("notes.md") == .refused("not a picture type Conn shows"))
        #expect(verdict("secret.txt") == .refused("not a picture type Conn shows"))
        #expect(verdict("missing.png") == .refused("not a file"))
        #expect(verdict("dir.png") == .refused("not a file"))
        #expect(verdict("a.png", size: MarkdownLinks.maxImageBytes + 1) == .refused("too big"))
        #expect(MarkdownLinks.localImage(path: "a.png", documentDirectory: nil) == .refused("not a path Conn can resolve"))
    }

    @Test func aLinkIsFollowedBeforeAnyCheckAndTheFileItLeadsToIsWhatIsCheckedAndServed() throws {
        let root = try scratchFolder(["shots/real.png", "secret.txt", "huge.png"])
        let fm = FileManager.default
        try fm.createSymbolicLink(at: root.appendingPathComponent("latest.png"), withDestinationURL: root.appendingPathComponent("shots/real.png"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("pic.png"), withDestinationURL: root.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("big-link.png"), withDestinationURL: root.appendingPathComponent("huge.png"))
        // A link to a picture is served from the picture it leads to.
        #expect(MarkdownLinks.localImage(path: "latest.png", documentDirectory: root) == .serve(root.appendingPathComponent("shots/real.png").resolvingSymlinksInPath(), mimeType: "image/png"))
        // A link named like a picture that leads to a text file is not a picture.
        #expect(MarkdownLinks.localImage(path: "pic.png", documentDirectory: root) == .refused("not a picture type Conn shows"))
        // The size that counts is the target's, not the link's own: the checks are made on the resolved path.
        var asked: [String] = []
        let verdict = MarkdownLinks.localImage(path: "big-link.png", documentDirectory: root, lookup: { asked.append("lookup " + $0); return .regularFile }, size: { asked.append("size " + $0); return MarkdownLinks.maxImageBytes + 1 })
        #expect(verdict == .refused("too big"))
        let target = root.appendingPathComponent("huge.png").resolvingSymlinksInPath().path
        #expect(asked == ["lookup " + target, "size " + target])
    }

    @Test func aPictureIsReadNoFurtherThanTheLimit() throws {
        let root = try scratchFolder([])
        let small = root.appendingPathComponent("small.png"), edge = root.appendingPathComponent("edge.png"), over = root.appendingPathComponent("over.png")
        try Data(repeating: 1, count: 100).write(to: small)
        try Data(repeating: 2, count: MarkdownLinks.maxImageBytes).write(to: edge)
        try Data(repeating: 3, count: MarkdownLinks.maxImageBytes + 1).write(to: over)
        #expect(MarkdownLinks.readImage(small)?.count == 100)
        #expect(MarkdownLinks.readImage(edge)?.count == MarkdownLinks.maxImageBytes)
        #expect(MarkdownLinks.readImage(over) == nil)
        #expect(MarkdownLinks.readImage(root.appendingPathComponent("missing.png")) == nil)
    }

    @Test func theSchemeAddressesAreTakenApartAndOnlyOurShapesCount() {
        func p(_ s: String) -> MarkdownLinks.DocAddress? { MarkdownLinks.parse(URL(string: s)!) }
        #expect(p("conn-doc://t1/file?p=images%2Fa%20b.png") == .file(token: "t1", path: "images/a b.png"))
        #expect(p("conn-doc://t1/remote?u=https%3A%2F%2Fx.example%2Fp.gif%3Fa%3D1") == .remote(token: "t1", address: "https://x.example/p.gif?a=1"))
        #expect(p("conn-doc://t1/other?p=x") == nil)
        #expect(p("conn-doc://t1/file") == nil)
        #expect(p("https://t1/file?p=x") == nil)
    }

    @Test func remoteAndExternalAddressesAreCheckedBeforeAnythingIsFetchedOrOpened() {
        #expect(MarkdownLinks.remoteImageURL("https://cdn.example.org/a.png")?.host == "cdn.example.org")
        #expect(MarkdownLinks.remoteImageURL("http://cdn.example.org/a.png") != nil)
        for bad in ["ftp://x.example/a.png", "file:///etc/passwd", "https://user:pw@x.example/a.png", "https://", "javascript:alert(1)", "//x.example/a.png", ""] {
            #expect(MarkdownLinks.remoteImageURL(bad) == nil, "\(bad)")
        }
        #expect(MarkdownLinks.externalURL("https://example.com", kind: "web") != nil)
        #expect(MarkdownLinks.externalURL("mailto:a@example.com", kind: "mail") != nil)
        #expect(MarkdownLinks.externalURL("mailto:a@example.com", kind: "web") == nil)
        #expect(MarkdownLinks.externalURL("file:///etc/passwd", kind: "web") == nil)
        #expect(MarkdownLinks.externalURL("https://example.com", kind: "file") == nil)
    }

    @Test func theContentsListSitsBesideThePageOnlyWhenThereIsRoom() {
        #expect(MarkdownLayout.contents(columnWidth: 500) == .popover)
        #expect(MarkdownLayout.contents(columnWidth: 659) == .popover)
        #expect(MarkdownLayout.contents(columnWidth: 660) == .side(width: 200))
        #expect(MarkdownLayout.contents(columnWidth: 900) == .side(width: 225))
        #expect(MarkdownLayout.contents(columnWidth: 1600) == .side(width: 300))
        // At the switch the page keeps at least 440 points.
        if case .side(let w) = MarkdownLayout.contents(columnWidth: MarkdownLayout.sideBySideMinWidth) { #expect(MarkdownLayout.sideBySideMinWidth - w - 1 >= 440) }
    }

    @Test func theListIndentsFromTheShallowestHeadingAndNeverMoreThanThreeSteps() {
        #expect(MarkdownLayout.indent(level: 2, shallowest: 2) == 0)
        #expect(MarkdownLayout.indent(level: 3, shallowest: 2) == 1)
        #expect(MarkdownLayout.indent(level: 6, shallowest: 1) == 3)
        #expect(MarkdownLayout.indent(level: 1, shallowest: 2) == 0)
    }

    @Test func linesAndOffsetsCorrespond() {
        let t = "a\nbb\n\nccc\n"
        #expect(MarkdownLines.line(atUTF16Offset: 0, in: t) == 0)
        #expect(MarkdownLines.line(atUTF16Offset: 2, in: t) == 1)
        #expect(MarkdownLines.line(atUTF16Offset: 5, in: t) == 2)
        #expect(MarkdownLines.line(atUTF16Offset: 6, in: t) == 3)
        #expect(MarkdownLines.line(atUTF16Offset: 999, in: t) == 4)
        #expect(MarkdownLines.utf16Offset(ofLine: 0, in: t) == 0)
        #expect(MarkdownLines.utf16Offset(ofLine: 1, in: t) == 2)
        #expect(MarkdownLines.utf16Offset(ofLine: 3, in: t) == 6)
        #expect(MarkdownLines.utf16Offset(ofLine: 99, in: t) == t.utf16.count)
        let emoji = "😀\nx"      // two UTF-16 units before the newline
        #expect(MarkdownLines.utf16Offset(ofLine: 1, in: emoji) == 3 && MarkdownLines.line(atUTF16Offset: 3, in: emoji) == 1)
    }

    @Test func theCurrentHeadingIsTheLastOneAtOrAboveALine() {
        let hs = [MarkdownHeading(id: "a", level: 1, text: "A", line: 2), MarkdownHeading(id: "b", level: 2, text: "B", line: 10)]
        #expect(MarkdownLines.heading(atLine: 0, in: hs) == nil)
        #expect(MarkdownLines.heading(atLine: 2, in: hs)?.id == "a")
        #expect(MarkdownLines.heading(atLine: 9, in: hs)?.id == "a")
        #expect(MarkdownLines.heading(atLine: 50, in: hs)?.id == "b")
    }
}
