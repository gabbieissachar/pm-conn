import Testing
import Foundation
@testable import ConnReader

/// The reader's own links: made in one place, read back in one place, and nothing else is one.
@Suite("Native reader: the reader's own links") struct ReaderActionTests {
    func parse(_ s: String) -> ReaderAction? { URL(string: s).flatMap(ReaderAction.init) }

    @Test func eachActionReadsBackExactly() {
        for key in ["reply", "run:3", "run:3:all", "note:1", "earlier", "a-b_c"] { #expect(parse(ReaderAction.toggle(key).link) == .toggle(key), "\(key)") }
        #expect(parse(ReaderAction.copyCode.link) == .copyCode)
        for i in [0, 1, 11, 99_999] { #expect(parse(ReaderAction.step(i).link) == .step(i), "\(i)") }
        for path in ["/Users/me/notes/plan.md", "/a b/c&d=e+f#g?h%i/é.md", "/tmp/x.md"] { #expect(parse(ReaderAction.file(path).link) == .file(path), "\(path)") }
    }

    @Test func aLinkThatIsNotExactlyOneOfThemIsNothing() {
        for bad in ["https://example.com/", "conn-reader:toggle", "conn-reader:toggle?k=", "conn-reader:toggle?k=Reply", "conn-reader:toggle?k=a%20b", "conn-reader:toggle?k=reply&x=1",
                    "conn-reader:toggle?j=reply", "conn-reader:copy?x=1", "conn-reader:file", "conn-reader:file?p=relative.md", "conn-reader:file?p=", "conn-reader:file?p=%2Ftmp%2Fa%00b.md",
                    "conn-reader:file?p=%2Ftmp%2Fa%0Ab.md", "conn-reader:unknown?k=reply", "conn-reader:step", "conn-reader:step?i=", "conn-reader:step?i=-1", "conn-reader:step?i=1.5", "conn-reader:step?i=1000000", "conn-reader:step?k=1", "conn-reader:step?i=1&i=2", "conn-reader://host/toggle?k=reply", "conn-reader:toggle?k=reply#frag", "other:toggle?k=reply", "file:///etc/passwd"] {
            #expect(parse(bad) == nil, "\(bad)")
        }
        #expect(parse("conn-reader:toggle?k=" + String(repeating: "a", count: 65)) == nil)
        #expect(parse("conn-reader:toggle?k=" + String(repeating: "a", count: 64)) == .toggle(String(repeating: "a", count: 64)))
        #expect(parse(ReaderAction.file("/" + String(repeating: "a", count: 1024)).link) == nil, "a path over PATH_MAX is never taken")
        #expect(parse(ReaderAction.file("/" + String(repeating: "a", count: 1023)).link) != nil)
    }

    @Test func aMarkdownLinkNeverBecomesOne() {
        // Only web addresses become links in a turn's text, so a reply cannot plant one of these.
        let blocks = Markdown.blocks("[open it](conn-reader:file?p=/etc/hosts) and [web](https://example.com/x) and <conn-reader:copy>")
        let links = blocks.flatMap { b -> [Inline] in if case .paragraph(let i) = b { return i } else { return [] } }.compactMap(\.link)
        #expect(links.map(\.absoluteString) == ["https://example.com/x"])
    }
}
