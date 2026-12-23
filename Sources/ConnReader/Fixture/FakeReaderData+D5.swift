// A made-up conversation for slice D5's files (ROADMAP N139): turns that name a markdown file, a table file, an HTML page and a picture, by path and by short
// name, in the reader's shapes (the turn's `documents` and `input_documents` ids, and the object's `documents` map of light records). Every name is invented.
// The registry's copy points into `/example/files`, which is not there; the Mac check writes ordinary text files into a folder of its own and passes it.
import Foundation

extension FakeReaderData {
    public static let filesSession = "00000000-0000-4000-8000-0000000000d5"
    /// The folder the registry's copy names: made up, so no file is there.
    public static let filesFolder = "/example/files"

    /// The ids of the files, as the builder writes them (ten characters; here invented words).
    public enum FileID {
        public static let plan = "d5plan0001", numbers = "d5nums0002", page = "d5page0003", shot = "d5shot0004", gone = "d5gone0005", note = "d5note0006",
                          odd = "d5odd00007", spaces = "d5spac0008", unnamed = "d5none0009", other = "d5lone0010"
        public static func part(_ n: Int) -> String { String(format: "d5part%04d", n) }
    }

    /// How many files the "many" turn names (more than a turn's chips show).
    public static let filesMany = 11

    /// The object's `documents` map: the light record of each file, without text (`kind` is absent for markdown). `folder` is where the files are (the
    /// `path` of each); `shown` is how the page words that folder in a record's `dir` (the home-relative form), the folder itself when none.
    public static func filesDocuments(folder: String, shown: String? = nil) -> [String: [String: Any]] {
        let f = shown ?? folder
        func rec(_ id: String, _ name: String, _ dir: String, kind: String? = nil, mention: String = "", at: Double) -> [String: Any] {
            let real = folder + String(dir.dropFirst(f.count))
            var r: [String: Any] = ["id": id, "name": name, "path": name.isEmpty ? real + "/unnamed.md" : real + "/" + name, "dir": dir, "mention": mention, "mtime": at]
            if let kind { r["kind"] = kind; r["size"] = 2048 } else { r["lazy"] = true }
            return r
        }
        let t = 1_796_000_000.0
        var out: [String: [String: Any]] = [
            FileID.plan: rec(FileID.plan, "plan.md", f + "/notes", mention: "plan.md", at: t + 1),
            FileID.numbers: rec(FileID.numbers, "numbers.csv", f + "/notes", kind: "text", mention: "numbers.csv", at: t + 2),
            FileID.page: rec(FileID.page, "index.html", f + "/site", kind: "html", mention: "index.html", at: t + 3),
            FileID.shot: rec(FileID.shot, "shot.png", f + "/site", kind: "image", mention: "shot.png", at: t + 4),
            FileID.gone: rec(FileID.gone, "gone.md", f + "/notes", mention: "gone.md", at: t + 5),
            FileID.note: rec(FileID.note, "archive.bin", f + "/other", kind: "note", at: t + 6),
            FileID.odd: rec(FileID.odd, "thing.xyz", f + "/other", kind: "something-new", at: t + 7),
            FileID.spaces: rec(FileID.spaces, "my plan v2.md", f + "/side", mention: "my plan v2.md", at: t + 8),
            FileID.unnamed: rec(FileID.unnamed, "", f + "/side", at: t + 9),
            FileID.other: rec(FileID.other, "other.md", f + "/solo", mention: "other.md", at: t + 10),
        ]
        for n in 1...filesMany { out[FileID.part(n)] = rec(FileID.part(n), "part\(n).md", f + "/many", mention: "part\(n).md", at: t + 20 + Double(n)) }
        return out
    }

    /// The turns: a reply naming two files, a reply naming a page and a picture, a message naming two files, a reply with a missing id, a gone file, a note, a
    /// kind nobody knows and a file with no name, a reply naming more files than a turn shows, and a reply naming a file an earlier turn named.
    public static func filesExchanges(id: String) -> [[String: Any]] {
        let t0 = 1_796_000_000.0
        /// `files` are the ids the reply names, `inFiles` the ids the message names.
        func turn(_ n: Int, _ message: String, _ reply: String, files: [String] = [], inFiles: [String] = []) -> [String: Any] {
            var e = exchange(id, n, at: t0 + Double(n) * 600, reply: reply, input: message, steps: 0)
            e["verdict"] = "no-action"
            e["source"] = "captain"
            if !files.isEmpty { e["documents"] = files }
            if !inFiles.isEmpty { e["input_documents"] = inFiles }
            return e
        }
        return [
            turn(0, "Where is the plan?", "The plan is in `plan.md`, and the numbers are in numbers.csv beside it.", files: [FileID.plan, FileID.numbers]),
            turn(1, "Show me the site.", "The page is index.html and the picture of it is shot.png.", files: [FileID.page, FileID.shot]),
            turn(2, "Please read plan.md and my plan v2.md before you answer.", "I read both.", inFiles: [FileID.plan, FileID.spaces]),
            turn(3, "What else is there?", "A file that is gone, a missing record, a note, a kind nobody knows and a file with no name.",
                 files: [FileID.gone, "d5missing9", FileID.note, FileID.odd, FileID.unnamed]),
            turn(4, "List the parts.", "The parts are part1.md to part\(filesMany).md.", files: (1...filesMany).map { FileID.part($0) }),
            turn(5, "And the plan again?", "Back to plan.md, and one more file, other.md.", files: [FileID.plan, FileID.other]),
        ]
    }

    /// The conversation: its turns and its `documents` map, for a folder where the files are (or are not).
    public static func filesConversation(folder: String = filesFolder, shown: String? = nil) -> Conversation {
        Conversation(id: filesSession, pane: "Documents", exchanges: filesExchanges(id: filesSession), objectFields: ["documents": filesDocuments(folder: folder, shown: shown)])
    }
}
