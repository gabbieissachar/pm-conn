import Testing
import Foundation
@testable import ConnReader

/// How a file named by its absolute path is found: the reader page's rules (`setup/transcript-reader/filerefs.test.js`) with the owner's
/// choice that any file counts, not only `.md`, and its cases for what stays plain text.
@Suite("Native reader: file paths in a reply") struct FileRefsTests {
    func paths(_ text: String) -> [String] { let ns = text as NSString; return FileRefs.scan(text).map { ns.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)) } }

    @Test func anAbsolutePathToAMarkdownFileInProseIsFoundWhereItIsAndNothingAroundIt() {
        let text = "The plan is at /Users/me/work/plan.md and the notes are in /tmp/notes-2.md, (see /var/x/y.md). Done."
        #expect(paths(text) == ["/Users/me/work/plan.md", "/tmp/notes-2.md", "/var/x/y.md"])
        #expect(FileRefs.scan(text).map(\.path) == paths(text))
        #expect(paths("/Users/me/plan.md") == ["/Users/me/plan.md"], "at the start of the text")
        #expect(paths("Open `/a/b.md` now").count == 1)
        #expect(paths("/a/b.md:12 and /a/c.md#top") == ["/a/b.md", "/a/c.md"], "a line number or an anchor is not part of the file")
        #expect(paths("Folders with dots: /Users/me/.claude/projects/-Users-me-x/notes.v2.md") == ["/Users/me/.claude/projects/-Users-me-x/notes.v2.md"])
        // Offsets are UTF-16, so a path after an accented word is found where it is.
        let accented = "café /tmp/é.md"
        #expect(paths(accented) == ["/tmp/é.md"])
    }

    @Test func anyFileWithAnExtensionIsFoundNotOnlyMarkdown() {
        let text = "Data in /tmp/data.csv and /tmp/rows.tsv, the log /var/log/system.log, code /Users/me/Sources/Mirror.swift:42 and /opt/app/config.yaml. Also /tmp/a.tar.gz."
        #expect(paths(text) == ["/tmp/data.csv", "/tmp/rows.tsv", "/var/log/system.log", "/Users/me/Sources/Mirror.swift", "/opt/app/config.yaml", "/tmp/a.tar.gz"])
        #expect(paths("the file /Users/me/plan.md.bak and /Users/me/plan.mdx") == ["/Users/me/plan.md.bak", "/Users/me/plan.mdx"], "a longer name is another file, and a file")
        #expect(paths("Sentence ends with /tmp/notes.txt.") == ["/tmp/notes.txt"], "the full stop is not part of the file")
    }

    @Test func whatIsNotOneFileIsLeftAlone() {
        for text in ["See https://example.com/docs/readme.md for it", "file:///Users/me/readme.md", "docs/readme.md and ./notes.md and ../up.md", "~/notes/plan.md",
                     "/Users/me/../other/plan.md", "/Users/me/./plan.md", "two slashes //Users/me/plan.md", "plan.md alone", "a/b/c.md",
                     // An absolute path with no extension, a folder, a route and a version are not files to open.
                     "a command: cat /etc/hosts", "type /clear or /compact", "the folder /Users/me/work/ and /usr/local/bin", "route /api/transcript-reader/steps", "at /usr/local/v1.2 now",
                     "and/or, 1/2, x/y.z"] {
            #expect(paths(text).isEmpty, "\(text)")
        }
    }

    @Test func aCodeSpanIsAPathOnlyWhenAllOfItIs() {
        #expect(FileRefs.whole("/Users/me/work/plan.md") == "/Users/me/work/plan.md")
        #expect(FileRefs.whole("/tmp/data.csv") == "/tmp/data.csv" && FileRefs.whole("/var/log/system.log") == "/var/log/system.log")
        #expect(FileRefs.whole("/Users/me/My Notes/plan.md") == "/Users/me/My Notes/plan.md", "a folder with a space is fine inside a code span")
        for text in ["cat /Users/me/plan.md", "plan.md", "~/plan.md", "docs/plan.md", "/Users/me/../plan.md", "/a//b.md", "", "/clear", "/etc/hosts", "/tmp/dir/", "/usr/local/v1.2", "git diff -- /tmp/a.swift"] {
            #expect(FileRefs.whole(text) == nil, "\(text)")
        }
    }
}
