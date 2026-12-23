// Creating a markdown file from the Editor (`NewMarkdownFile`): the name it gets, the free default name, and the one write that makes the file without ever
// replacing one. Every file here is invented, in a scratch folder under the temp directory.
import Testing
import Foundation
@testable import ConnCore

@Suite("New markdown file") struct NewMarkdownFileTests {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: "/tmp/conn-invented/\(path)") }

    @Test func aNameWithoutAMarkdownExtensionGetsMdAndOneWithItKeepsIt() {
        #expect(NewMarkdownFile.normalized(url("notes")).lastPathComponent == "notes.md")
        #expect(NewMarkdownFile.normalized(url("Meeting notes")).lastPathComponent == "Meeting notes.md")
        for kept in ["a.md", "b.markdown", "c.mdown", "D.MD", "e.Markdown"] { #expect(NewMarkdownFile.normalized(url(kept)).lastPathComponent == kept, "\(kept)") }
    }

    @Test func aNameWithAnotherExtensionIsStillMadeMarkdown() {
        #expect(NewMarkdownFile.normalized(url("todo.txt")).lastPathComponent == "todo.txt.md")
        #expect(NewMarkdownFile.normalized(url("v1.2")).lastPathComponent == "v1.2.md")
        #expect(NewMarkdownFile.normalized(url("notes.mdx")).lastPathComponent == "notes.mdx.md")
    }

    @Test func theFolderOfANameIsKept() {
        #expect(NewMarkdownFile.normalized(url("docs/design/plan")).path == "/tmp/conn-invented/docs/design/plan.md")
        #expect(NewMarkdownFile.normalized(url("docs/design/plan.md")).path == "/tmp/conn-invented/docs/design/plan.md")
    }

    @Test func theDefaultNameIsUntitledMdAndCountsUpPastTheNamesTaken() {
        let dir = url("")
        #expect(NewMarkdownFile.suggestedName(in: dir, exists: { _ in false }) == "Untitled.md")
        #expect(NewMarkdownFile.suggestedName(in: dir, exists: { $0.lastPathComponent == "Untitled.md" }) == "Untitled 2.md")
        let three: Set<String> = ["Untitled.md", "Untitled 2.md", "Untitled 3.md"]
        #expect(NewMarkdownFile.suggestedName(in: dir, exists: { three.contains($0.lastPathComponent) }) == "Untitled 4.md")
        // A gap is filled: the first free name, not the next after the highest.
        #expect(NewMarkdownFile.suggestedName(in: dir, exists: { $0.lastPathComponent == "Untitled.md" || $0.lastPathComponent == "Untitled 3.md" }) == "Untitled 2.md")
    }

    @Test func theDefaultNameLooksAtTheRealFolderWhenNoneIsGiven() throws {
        let dir = try scratchFolder([])
        #expect(NewMarkdownFile.suggestedName(in: dir) == "Untitled.md")
        _ = try NewMarkdownFile.create(at: dir.appendingPathComponent("Untitled.md"))
        #expect(NewMarkdownFile.suggestedName(in: dir) == "Untitled 2.md")
    }

    @Test func createMakesAnEmptyMarkdownFileThatTheEditorOpensAsMarkdown() throws {
        let dir = try scratchFolder([], folders: ["notes"])
        let outcome = try NewMarkdownFile.create(at: dir.appendingPathComponent("notes/Meeting"))
        let made = dir.appendingPathComponent("notes/Meeting.md")
        #expect(outcome == .created(made))
        #expect((try Data(contentsOf: made)).isEmpty)
        let doc = try TextFile.open(made)
        #expect(doc.isMarkdown && doc.kind == .text && doc.text.isEmpty && !doc.isDirty && doc.title == "Meeting.md")
    }

    @Test func aTextTypedIntoTheNewFileSavesToTheSameFile() throws {
        let dir = try scratchFolder([])
        guard case .created(let made) = try NewMarkdownFile.create(at: dir.appendingPathComponent("plan")) else { Issue.record("not created"); return }
        let doc = try TextFile.open(made)
        doc.text = "# Plan\n\nFirst line.\n"
        #expect(doc.isDirty)
        try doc.save()
        #expect(try String(contentsOf: made, encoding: .utf8) == "# Plan\n\nFirst line.\n")
    }

    @Test func createNeverReplacesAFileThatIsAlreadyThere() throws {
        let dir = try scratchFolder(["Keep.md"])
        let target = dir.appendingPathComponent("Keep.md")
        let before = try String(contentsOf: target, encoding: .utf8)
        #expect(before.contains("invented text of Keep.md"))
        #expect(try NewMarkdownFile.create(at: target) == .existed(target))
        // The same name without its extension is the same file.
        #expect(try NewMarkdownFile.create(at: dir.appendingPathComponent("Keep")) == .existed(target))
        #expect(try String(contentsOf: target, encoding: .utf8) == before)
    }

    @Test func createRefusesAMissingFolderAndAFolderThatHasTheName() throws {
        let dir = try scratchFolder([], folders: ["taken.md"])
        #expect(throws: TextFileError.self) { try NewMarkdownFile.create(at: dir.appendingPathComponent("nowhere/new.md")) }
        #expect(throws: TextFileError.self) { try NewMarkdownFile.create(at: dir.appendingPathComponent("taken")) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("nowhere").path))
    }

    @Test func createWritesNothingElseInTheFolder() throws {
        let dir = try scratchFolder(["a.md", "b.txt"])
        _ = try NewMarkdownFile.create(at: dir.appendingPathComponent("c"))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(names == ["a.md", "b.txt", "c.md"], "\(names)")
    }
}
