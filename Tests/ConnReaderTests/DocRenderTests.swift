import Testing
import Foundation
@testable import ConnReader

/// Slice Q10: a markdown file as styled text. The contents list is held to the page's own answers (`DocFilesParityData`).
@Suite("Native reader: a document's text") struct DocRenderTests {
    struct Parity: Decodable {
        struct Contents: Decodable {
            struct Row: Decodable { let indent: Int; let text: String }
            let name: String; let source: String; let headings: Int; let list: [Row]
        }
        let contents: [Contents]
    }

    func style(_ t: TurnText, at offset: Int) -> StyleKey? {
        var at = 0
        for r in t.runs {
            if offset < at + Int(r.length) { return t.styles[Int(r.style)] }
            at += Int(r.length)
        }
        return nil
    }

    func font(_ t: TurnText, at offset: Int) -> Float? { style(t, at: offset)?.font.size }
    func measure(_ t: TurnText, at offset: Int) -> Float? { style(t, at: offset)?.para.measure }

    @Test func theContentsListIsThePages() throws {
        for want in try JSONDecoder().decode(Parity.self, from: Data(DocFilesParityData.json.utf8)).contents {
            let r = DocRender.markdown(want.source, uid: "doc:a")
            #expect(r.headings.count == want.headings, "\(want.name): headings")
            let list = DocBrowse.contents(levels: r.headings.map(\.level))
            #expect(list.map(\.indent) == want.list.map(\.indent), "\(want.name): how far in")
            #expect(list.map { r.headings[$0.heading].words } == want.list.map(\.text), "\(want.name): entries")
        }
    }

    @Test func eachHeadingSaysWhereItSitsAndHasThePagesSize() {
        let r = DocRender.markdown("---\ntitle: x\n---\n# Plan\n\nIntro.\n\n## Goal with `code` and **bold**\n\n### Steps\n\n#### Small\n", uid: "doc:a")
        let text = r.text.text as NSString
        #expect(r.headings.map(\.words) == ["Plan", "Goal with code and bold", "Steps", "Small"])
        for h in r.headings { #expect(text.substring(from: h.offset).hasPrefix(h.words), "\(h.words)") }
        #expect(r.headings.map { font(r.text, at: $0.offset) } == [24, 20, 17, 15])
        #expect(r.headings.allSatisfy { measure(r.text, at: $0.offset) == 560 }, "capped at the reading width, as prose is")
        // The box says "front matter" on its top edge: a code box's language is kept for the drawing (slice Q8), not as text.
        #expect(r.text.links.contains("front matter") && r.text.text.contains("title: x") && !r.text.text.contains("front matter"))
        #expect(r.text.length == (r.text.text as NSString).length)
    }

    @Test func aPathInAFileIsNotALink() {
        let r = DocRender.markdown("See /tmp/notes/plan.md and `/tmp/notes/other.md`.\n\n# /tmp/notes/head.md\n\n[web](https://example.com/a)", uid: "doc:a")
        #expect(r.text.links == ["https://example.com/a"])
        #expect(r.text.text.contains("/tmp/notes/plan.md") && r.text.text.contains("/tmp/notes/other.md") && r.text.text.contains("/tmp/notes/head.md"))
    }

    @Test func aChangedFileIsANewText() {
        #expect(DocRender.markdown("a", uid: "doc:a").text.hash != DocRender.markdown("b", uid: "doc:a").text.hash)
        #expect(DocRender.markdown("", uid: "doc:a").headings.isEmpty)
        #expect(DocRender.markdown("a\r\n# B", uid: "doc:a").headings.map(\.words) == ["B"])
    }
}
