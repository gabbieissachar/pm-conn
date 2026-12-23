import Testing
import Foundation
@testable import ConnCore

/// A file that is opened again while its tab is still open shows what is on disk now (README "Opening a file shows what is on disk now"): `TextFile.refreshFromDisk`.
@Suite("Editor document opened again") struct TextFileRefreshTests {
    private func tempFile(_ name: String, _ content: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    /// The file's modification time to the nanosecond (a `Date` does not carry it back exactly).
    private func modified(_ url: URL) -> timespec {
        var info = stat()
        _ = stat(url.path, &info)
        return info.st_mtimespec
    }

    /// Another program saves the file: new bytes and a modification time that is never the one before, or exactly `keepingTheTimeOf` when a copy keeps it (`cp -p`, a restore, git).
    private func save(_ url: URL, _ content: String, keepingTheTimeOf time: timespec? = nil) throws {
        try Data(content.utf8).write(to: url, options: .atomic)
        if let time = time {
            var times = [time, time]
            #expect(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
        } else {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: url.path)
        }
    }

    @Test func aTabThatHasNoEditsTakesTheTextThatIsOnDiskNow() throws {
        let url = try tempFile("plan.md", "# Plan\n\nALPHA\n")
        let doc = try TextFile(opening: url)
        try save(url, "# Plan\n\nBRAVO, a longer line\n")
        let revision = doc.revision
        let replaced = doc.refreshFromDisk()
        #expect(replaced)
        #expect(doc.text == "# Plan\n\nBRAVO, a longer line\n" && doc.savedText == doc.text)
        #expect(!doc.isDirty && !doc.changedOnDisk && !doc.deletedOnDisk)
        #expect(doc.revision > revision)
    }

    @Test func aFileThatDidNotChangeIsLeftAloneAndItsBannerGoesAway() throws {
        let url = try tempFile("plan.md", "# Plan\n")
        let doc = try TextFile(opening: url)
        // Touched, not changed: the stamp moves, the words do not.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        doc.checkDisk()
        #expect(doc.changedOnDisk)
        let revision = doc.revision
        let replaced = doc.refreshFromDisk()
        #expect(!replaced)
        #expect(doc.revision == revision && doc.text == "# Plan\n")
        #expect(!doc.changedOnDisk)
        // The stamp was taken again, so saving does not say the file changed.
        doc.text += "more\n"
        #expect(throws: Never.self) { try doc.save() }
    }

    @Test func aTabWithUnsavedEditsKeepsThemAndSaysAtOnceThatTheFileMovedOn() throws {
        let url = try tempFile("plan.md", "# Plan\n\nALPHA\n")
        let doc = try TextFile(opening: url)
        doc.text += "MY LINE\n"
        try save(url, "# Plan\n\nBRAVO\n")
        #expect(!doc.changedOnDisk)
        let replaced = doc.refreshFromDisk()
        #expect(!replaced)
        #expect(doc.text == "# Plan\n\nALPHA\nMY LINE\n" && doc.isDirty)
        #expect(doc.changedOnDisk)
        // Nothing of the person's is lost and nothing on disk is overwritten without a word: saving still refuses.
        #expect(throws: TextFileError.changedOnDisk) { try doc.save() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Plan\n\nBRAVO\n")
    }

    @Test func aCopyThatKeepsTheSizeAndTheModificationTimeIsStillSeen() throws {
        let url = try tempFile("plan.md", "# Plan\n\nGOLF\n")
        let doc = try TextFile(opening: url)
        let stamp = DiskStamp.read(url)
        try save(url, "# Plan\n\nGOLD\n", keepingTheTimeOf: modified(url))
        #expect(DiskStamp.read(url) == stamp)
        doc.checkDisk()
        #expect(!doc.changedOnDisk)   // the poll cannot see it
        #expect(doc.refreshFromDisk())
        #expect(doc.text == "# Plan\n\nGOLD\n")
    }

    @Test func aFileThatGrewPastTheLimitShowsAsItsFirstMegabyteAndComesBackEditable() throws {
        let url = try tempFile("plan.md", "# Plan\n")
        let doc = try TextFile(opening: url)
        let line = "A line of filler text to make this file larger than the editor edits.\n"
        try save(url, "# Plan\n\n" + String(repeating: line, count: TextFile.sizeLimit / line.utf8.count + 100))
        #expect(doc.refreshFromDisk())
        #expect(doc.kind == .large && doc.isReadOnly && !doc.isDirty)
        #expect(doc.text.utf8.count <= TextFile.headLimit && doc.totalBytes > TextFile.sizeLimit)
        try save(url, "# Plan, small again\n")
        #expect(doc.refreshFromDisk())
        #expect(doc.kind == .text && !doc.isReadOnly && doc.text == "# Plan, small again\n")
        doc.text += "typed\n"
        #expect(throws: Never.self) { try doc.save() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Plan, small again\ntyped\n")
    }

    @Test func aFileThatStoppedBeingTextShowsAsAPlaceholder() throws {
        let url = try tempFile("plan.md", "# Plan\n")
        let doc = try TextFile(opening: url)
        try Data([0x41, 0x00, 0x42]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: url.path)
        #expect(doc.refreshFromDisk())
        #expect(doc.kind == .binary && doc.text.isEmpty)
    }

    @Test func aFileThatIsGoneLeavesTheTabAsItIsAndSaysSo() throws {
        let url = try tempFile("plan.md", "# Plan\n")
        let doc = try TextFile(opening: url)
        try FileManager.default.removeItem(at: url)
        let replaced = doc.refreshFromDisk()
        #expect(!replaced)
        #expect(doc.text == "# Plan\n" && doc.deletedOnDisk)
    }

    @Test func aByteOrderMarkThatAppearedIsKeptOnSave() throws {
        let url = try tempFile("plan.md", "# Plan\n")
        let doc = try TextFile(opening: url)
        try Data([0xEF, 0xBB, 0xBF] + Array("# Plan\n".utf8)).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: url.path)
        #expect(doc.refreshFromDisk())
        #expect(doc.text == "# Plan\n")
        doc.text += "more\n"
        try doc.save()
        #expect(try Data(contentsOf: url).starts(with: [0xEF, 0xBB, 0xBF]))
    }

    @Test func aFileOpenedThroughALinkIsReadFromItsTarget() throws {
        let target = try tempFile("AGENTS.md", "original\n")
        let link = target.deletingLastPathComponent().appendingPathComponent("CLAUDE.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let doc = try TextFile(opening: link)
        try save(target, "the agent wrote this\n")
        #expect(doc.refreshFromDisk())
        #expect(doc.text == "the agent wrote this\n" && doc.url == link)
    }

    @Test func aDocumentWithNoFileIsLeftAlone() {
        let doc = TextFile(text: "draft")
        #expect(!doc.refreshFromDisk())
        #expect(doc.text == "draft")
    }
}
