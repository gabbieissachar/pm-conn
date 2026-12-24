// A made-up leader conversation whose home holds a great many files, for the cost of the Documents view's list (ROADMAP N275): hundreds of task
// folders, tens of thousands of pictures, documents and pages, a few tasks with hundreds of files and some files in no task. Seeded by nothing but the
// numbers asked for, so two runs make the same files. Every name is invented and no file is on disk: the list works from the records alone.
import Foundation

extension FakeReaderData {
    public static let bigHomeSession = "00000000-0000-4000-8000-000000000b16"
    /// The made-up home: as a record's `dir` words it (home-relative), and as its `path` does.
    public static let bigHomeShown = "~/example-home", bigHomePath = "/example/home/example-home"

    /// How the files are shared out. The defaults are the size the Files pane froze at: 24,058 files in 614 tasks and 92 in no task.
    public struct BigHome: Sendable {
        public var files: Int
        public var tasks: Int
        public var loose: Int
        /// Of every `files`, how many are pictures and how many pages; the rest are markdown.
        public var pictures: Int
        public var pages: Int
        public init(files: Int = 24_058, tasks: Int = 614, loose: Int = 92, pictures: Int = 15_258, pages: Int = 1_474) {
            self.files = files; self.tasks = tasks; self.loose = loose; self.pictures = pictures; self.pages = pages
        }
        /// The same shape at a fraction of the size.
        public func scaled(_ part: Int) -> BigHome { BigHome(files: files / part, tasks: tasks / part, loose: loose / part, pictures: pictures / part, pages: pages / part) }
    }

    public static func bigTaskID(_ n: Int) -> String { String(format: "made-up-task-%03d", n) }
    public static func bigFileID(_ n: Int) -> String { String(format: "%010x", 0x1000_0000 + n) }

    /// How many files each task holds: a few hold hundreds (the reader lists at most 400 a task), the rest share what is left.
    static func bigTaskSizes(_ home: BigHome) -> [Int] {
        let big = [400, 250, 163, 125, 328, 200]
        var sizes = [Int](repeating: 0, count: max(1, home.tasks))
        var left = max(0, home.files - home.loose)
        for (i, n) in big.enumerated() where i < sizes.count && left > 0 {
            sizes[i] = min(n, left); left -= sizes[i]
        }
        let first = min(big.count, sizes.count - 1), others = sizes.count - first
        for i in first..<sizes.count { sizes[i] += left / others }
        for i in 0..<(left % others) { sizes[first + i] += 1 }
        return sizes
    }

    /// The object's `documents` map and the leader's record.
    public static func bigHomeObjects(_ home: BigHome = BigHome()) -> (documents: [String: [String: Any]], leader: [String: Any]) {
        let t = 1_796_000_000.0
        var documents = [String: [String: Any]](minimumCapacity: home.files)
        var n = 0
        /// The kinds are spread evenly through the files, in the numbers asked for.
        func kind(_ n: Int) -> (kind: String?, ext: String) {
            let total = max(1, home.files)
            let slot = (n * 7919) % total
            if slot < home.pictures { return ("image", "png") }
            if slot < home.pictures + home.pages { return ("html", "html") }
            return (nil, "md")
        }
        func add(_ sub: String, at: Double) {
            let id = bigFileID(n), k = kind(n)
            let name = String(format: "made-up-%05d.", n) + k.ext
            var record: [String: Any] = ["id": id, "name": name, "path": bigHomePath + "/" + sub + "/" + name, "dir": bigHomeShown + "/" + sub, "mention": "", "mtime": at]
            if let kind = k.kind { record["kind"] = kind; record["size"] = 4096 } else { record["lazy"] = true }
            documents[id] = record
            n += 1
        }
        var tasks: [String: Any] = [:]
        for (task, size) in bigTaskSizes(home).enumerated() {
            let id = bigTaskID(task)
            for i in 0..<size { add("data/\(id)" + (i % 5 == 4 ? "/evidence" : i % 7 == 6 ? "/shots" : ""), at: t - Double(task) * 1_000 - Double(i)) }
            tasks[id] = ["title": "Made-up task \(task): measure the reader, the grid and the queue on a long day", "state": task % 3 == 0 ? "In flight" : "Done"]
        }
        for i in 0..<home.loose { add("notes/made-up-\(i % 9)", at: t - Double(i) * 500) }
        return (documents, ["dir": bigHomeShown, "board": "made-up-board", "tasks": tasks])
    }

    /// The conversation over a home of `home`'s size: its turns name the files that are in no task (the view lists those only when a turn names them),
    /// and the newest names a file of the first task too.
    public static func bigHomeConversation(_ home: BigHome = BigHome(), turns: Int = 12) -> Conversation {
        let objects = bigHomeObjects(home)
        var exchanges = exchanges(id: bigHomeSession, turns: turns, seed: 16)
        var named = [[String]](repeating: [], count: exchanges.count)
        for i in 0..<home.loose where !named.isEmpty { named[i % named.count].append(bigFileID(home.files - home.loose + i)) }
        if !named.isEmpty { named[named.count - 1].append(bigFileID(0)) }
        for (i, files) in named.enumerated() where !files.isEmpty { exchanges[i]["documents"] = files }
        return Conversation(id: bigHomeSession, pane: "Big home", exchanges: exchanges, objectFields: ["documents": objects.documents, "leader": objects.leader])
    }
}
