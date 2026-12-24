// The rules of the Documents view (parity slice Q10) that `DocFiles.swift` (slice D5) does not have: the file types and their marks, the lists by folder
// and by task, the words of Files > Folder, a code file's line numbers, the note for a file that is not shown, the contents list and the pointer of a
// message about a file. Each is the web page's own (`setup/transcript-reader/prototype/docfiles.js`, `docbatch.js` and a few lines of
// `template.html`); `Tests/ConnReaderTests/DocBrowseTests.swift` holds them to the answers the page's code gives. Pure: Foundation only, macOS and iOS.
import Foundation

/// The types the list's buttons narrow to, in the page's order.
public enum FileType: String, CaseIterable, Sendable {
    case md, html, image, code, text, note

    /// The word on the type's button.
    public var label: String {
        switch self {
        case .md: return "Docs"
        case .html: return "Pages"
        case .image: return "Pictures"
        case .code: return "Code"
        case .text: return "Text"
        case .note: return "Other"
        }
    }
}

public enum DocBrowse {
    // MARK: A record

    /// The record's kind; one with none is markdown.
    public static func kind(of d: DocumentRef) -> String { d.kind.isEmpty ? "md" : d.kind }

    /// The type it is counted under: a kind nobody knows is counted as markdown.
    public static func type(of d: DocumentRef) -> FileType { FileType(rawValue: kind(of: d)) ?? .md }

    /// The mark in front of a file's name; a note that may hold secrets keeps its own.
    public static func icon(kind: String, why: String = "") -> String {
        switch kind {
        case "note": return why == "secret" ? "\u{2298}" : "\u{25CC}"
        case "html": return "\u{25E7}"
        case "image": return "\u{25A3}"
        case "code": return "\u{2039}\u{203A}"
        case "text": return "\u{2261}"
        case "binary": return "\u{25CC}"
        case "secret": return "\u{2298}"
        default: return "\u{25A4}"
        }
    }

    /// The linked machine a file is on, from its id (`<machine>.<ten characters>`); nil for this node's own.
    public static func machine(ofID id: String) -> String? {
        // Most ids are this node's own and have no dot: they are answered without the pattern, which a list of thousands of files would run for each.
        guard let dot = id.firstIndex(of: "."), id.range(of: "^[a-z][a-z0-9-]{0,15}\\.[0-9a-f]{10}\\z", options: .regularExpression) != nil else { return nil }
        return String(id[..<dot])
    }

    // MARK: Times and sizes

    /// A list's time: the clock alone today, else the day and the clock. Empty for no time.
    public static func listedTime(_ at: Double, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard at > 0 else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX"); f.timeZone = timeZone; f.dateFormat = "d MMM"
        let date = Date(timeIntervalSince1970: at)
        let day = f.string(from: date), today = f.string(from: now)
        f.dateFormat = "HH:mm"
        return day == today ? f.string(from: date) : day + " " + f.string(from: date)
    }

    /// A size in a row and in a picture's bar: at least 1 KB, then MB with one decimal.
    public static func roundedSize(_ n: Int) -> String {
        n < 1024 * 1024 ? "\(max(1, Int((Double(n) / 1024).rounded()))) KB" : String(format: "%.1f MB", Double(n) / 1024 / 1024)
    }

    /// A size as a person reads it: bytes under a kilobyte, KB under a megabyte, else MB with a decimal.
    public static func sizeText(_ n: Int) -> String {
        if n < 1024 { return "\(n) \(n == 1 ? "byte" : "bytes")" }
        if n < 1024 * 1024 { return "\(Int((Double(n) / 1024).rounded())) KB" }
        return String(format: "%.1f MB", Double(n) / 1024 / 1024)
    }

    // MARK: A code or text file, and a file that is not shown

    /// The text with every line end as a line feed.
    public static func lines(_ text: String) -> String { text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }

    /// The file's lines as the view draws them: a closing line end does not start another, and an empty file has none.
    public static func sourceLines(_ text: String) -> [String] {
        let shown = lines(text)
        if shown.isEmpty { return [] }
        // By code point: a line feed can follow a character that would otherwise join it into one Swift character.
        var out = shown.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String(String.UnicodeScalarView($0)) }
        if shown.unicodeScalars.last == "\n" { out.removeLast() }
        return out
    }

    /// A line's number in the number column: right-aligned to the last line's, after a left-to-right mark so that a right-to-left line cannot move it.
    public static func numberCell(_ number: Int, of total: Int) -> String {
        let n = String(number)
        return "\u{200E}" + String(repeating: " ", count: max(0, String(total).count - n.count)) + n
    }

    /// How many lines, in words.
    public static func lineWords(_ n: Int) -> String { "\(n) \(n == 1 ? "line" : "lines")" }

    /// What a note says in place of a file the view does not show.
    public static func noteText(why: String, size: Int, limit: Int) -> String {
        if why == "secret" { return "This file may hold secrets, so the reader does not show it. Open it in the editor." }
        if why == "big" {
            let have = sizeText(size), most = sizeText(limit)
            return have == most ? "This file is just over the \(most) the reader shows. Open it in the editor."
                : "This file is \(have), over the \(most) the reader shows. Open it in the editor."
        }
        return "This file is not text, so the reader cannot show it. Open it in the editor."
    }

    /// What a picture's box says when the reader could not give the file: its own sentence, and for a file that is gone also where the conversation
    /// named it and where the reader looked (`template.html` goneNote).
    public static func goneNote(code: String, message: String, mention: String, path: String) -> String {
        if code != "gone" { return message.isEmpty ? "The file could not be opened." : message }
        let named = mention.isEmpty ? "This conversation named it" : "This conversation named it as \"\(mention)\""
        let looked = path.isEmpty ? ": nothing is there now." : ", and the reader looked for it at \(path): nothing is there now."
        return "\(message) \(named)\(looked) If it is only on a branch of a repository that is not checked out here, check that branch out, or open the file where it lives."
    }

    /// The view's words while no file is named (`template.html` renderDocViewIn).
    public static func emptyWords(byTask: Bool) -> String {
        (byTask ? "No file in a task folder or named in this session yet. " : "No file named in this session yet. ")
            // The page renders HTML here; this view does not yet, and says what it does instead.
            + "A markdown, HTML or image file that a message or reply names (such as `requirements.md`, a sketch's `.html` or a screenshot's `.png`) opens here: markdown with its contents list folded above it, an image fitted to the width. An HTML file opens in the browser."
    }

    /// The linked machines the folder's machine choice lists (`template.html` machineSwitch).
    public static func folderMachines(_ machines: [MachineStatus]) -> [MachineStatus] { machines.filter { !$0.isSelf && !$0.phone } }

    public static func servesFiles(_ m: MachineStatus) -> Bool { m.status == .up && m.caps.contains("files") }

    /// A linked machine's words in the folder's machine choice: its name, and why its folders cannot be read (`machines.js` filesReason).
    public static func machineChoice(_ m: MachineStatus, timeZone: TimeZone = .current) -> String {
        if servesFiles(m) { return m.label }
        let why: String
        switch m.status {
        case .needsUpdate: why = "\(m.label) needs an update before its files can be opened from here"
        case .down:
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB_POSIX"); f.timeZone = timeZone; f.dateFormat = "HH:mm"
            let since = m.since.flatMap { $0 == 0 ? nil : " since " + f.string(from: Date(timeIntervalSince1970: $0)) }
            why = "not reachable" + (since ?? "")
        case .up: why = "\(m.label)'s copy of the node is older than this one and cannot open its files yet: copy it again"
        }
        return "\(m.label) \u{00B7} \(why)"
    }

    /// The count line under the search box while words or a type narrow.
    public static func matchCount(_ found: Int, of total: Int) -> String { "\(found) of \(total) files" }

    /// The help on "Message about this file": a passage can be chosen in a markdown file alone.
    public static func messageHelp(kind: String) -> String {
        switch kind {
        case "html", "image", "note": return "Write to the session about this file"
        case "code", "text": return "Write to the session about the whole file."
        default: return "Write to the session about the whole file. Select a passage to comment on it."
        }
    }

    /// The line over a picture. A width of 0 (not decoded) adds no size in pixels.
    public static func pictureLine(changed: String, size: Int, width: Int, height: Int) -> String {
        let when = changed.isEmpty ? "As on disk now" : "As on disk now \u{00B7} changed \(changed)"
        return "\(when) \u{00B7} \(sizeText(size))" + (width > 0 ? " \u{00B7} \(width) \u{00D7} \(height) px" : "")
    }

    /// Where the file is, above its text: the last three folders, with "…/" only when some were left out, the name, and when it changed.
    public static func metaLine(dir: String, name: String, changed: String) -> String {
        var d = dir
        if d.hasSuffix("/.") { d.removeLast(2) }
        let parts = d.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let folder = parts.count > 3 ? "\u{2026}/" + parts.suffix(3).joined(separator: "/") : parts.joined(separator: "/")
        return "\(folder)/\(name)" + (changed.isEmpty ? "" : " \u{00B7} changed \(changed)")
    }

    // MARK: The contents list

    /// A document's front matter, when it opens with one, apart from the rest.
    public static func splitFrontMatter(_ text: String) -> (front: String?, body: String) {
        let rows = text.components(separatedBy: "\n")
        let fence = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }
        guard let first = rows.first, fence(first), let close = rows.indices.dropFirst().first(where: { fence(rows[$0]) }) else { return (nil, text) }
        return (rows[1..<close].joined(separator: "\n"), rows[(close + 1)...].joined(separator: "\n"))
    }

    /// The entries of the contents list: the headings of the three highest levels the file has, each with how far in it sits.
    public static func contents(levels: [Int]) -> [(heading: Int, indent: Int)] {
        guard let top = levels.min() else { return [] }
        return levels.indices.filter { levels[$0] <= top + 2 }.map { ($0, levels[$0] - top) }
    }

    // MARK: A message about a file

    /// What a pointer adds to a file's path when the session it goes to runs on another machine than the file is on.
    public static func onMachine(file: String?, session: String?, machines: [MachineStatus]) -> String {
        if file == session { return "" }
        let label = file.map { id in machines.first { $0.id == id }?.label ?? id } ?? machines.first(where: \.isSelf)?.label ?? "the machine that serves this page"
        return " (on \(label))"
    }

    /// `Re the file <path>, section "<heading>", the part "<words>": ` (`docBatch.pointer`).
    public static func filePointer(dir: String, name: String, onMachine: String = "", section: String = "", passage: String = "") -> String {
        var text = "Re the file \(dir)/\(name)\(onMachine)"
        if !section.isEmpty { text += ", section \"\(BarPointer.clip(section, 60))\"" }
        if !passage.isEmpty { text += ", the part \"\(BarPointer.clip(passage, 100))\"" }
        return text + ": "
    }

    // MARK: A leader's tasks

    /// A task of a leader's home, as the list shows it.
    public struct Task: Equatable, Sendable {
        public let id: String
        public let title: String
        public let state: String
        /// The home's backlog has a title for it.
        public let known: Bool
        /// How many more files of its folder the build left out.
        public let more: Int
    }

    /// A conversation of a firstmate or a secondmate.
    public static func isLeader(_ leader: Leader?) -> Bool { !(leader?.dir.isEmpty ?? true) }

    /// Whether a leader's files are grouped by task: they are unless the person chose by folder. Any other conversation's are by folder.
    public static func byTask(leader: Leader?, stored: String?) -> Bool { isLeader(leader) && stored != "folder" }

    /// The task whose folder a file's folder is in: the first folder under the home's `data/`.
    public static func taskID(_ dir: String, leader: Leader?) -> String? {
        guard let leader, !leader.dir.isEmpty else { return nil }
        let root = leader.dir + "/data/"
        guard dir.hasPrefix(root) else { return nil }
        let first = dir.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return first.isEmpty ? nil : first
    }

    /// The folders below the task's own, where the file is; empty when it is directly in it.
    public static func inside(_ dir: String, leader: Leader?) -> String {
        guard let leader, let id = taskID(dir, leader: leader) else { return "" }
        return String(dir.dropFirst(leader.dir.count + "/data/".count + id.count + 1))
    }

    /// The task a file is in. A leader's task folders are on its own machine: another machine can hold the same path, and its file is in no task.
    public static func taskID(of d: DocumentRef, leader: Leader?, machine: String?) -> String? {
        DocBrowse.machine(ofID: d.id) == machine ? taskID(d.dir, leader: leader) : nil
    }

    public static func task(_ id: String, leader: Leader) -> Task {
        let t = leader.tasks[id]
        let title = t?.title ?? ""
        return Task(id: id, title: title.isEmpty ? id : title, state: t?.state ?? "", known: !title.isEmpty, more: t?.more ?? 0)
    }

    /// What a find matches besides the name and the folder: the task's id and title.
    public static func taskText(_ d: DocumentRef, leader: Leader, machine: String?) -> String {
        guard let id = taskID(of: d, leader: leader, machine: machine) else { return "" }
        let t = task(id, leader: leader)
        return t.id + " " + t.title
    }

    /// The line under a file's name in a list of matches: its task and the folder in it, or its folder when it is in none.
    public static func taskWhere(_ d: DocumentRef, leader: Leader, machine: String?, max: Int = 30) -> String {
        guard let id = taskID(of: d, leader: leader, machine: machine) else { return DocFiles.tail(d.dir, max: max) }
        let t = task(id, leader: leader), sub = inside(d.dir, leader: leader)
        return t.id + (t.title != t.id ? " \u{00B7} " + t.title : "") + (sub.isEmpty ? "" : " \u{00B7} " + sub)
    }

    /// Newest first; files of the same time keep the later one in the list first.
    static func recent(_ a: DocFiles.Entry, _ b: DocFiles.Entry) -> Bool { a.at != b.at ? a.at > b.at : a.order > b.order }

    /// The same entries with their place in this list as their order.
    static func numbered(_ entries: [DocFiles.Entry]) -> [DocFiles.Entry] {
        entries.enumerated().map { DocFiles.Entry(doc: $0.element.doc, at: $0.element.at, order: $0.offset, turn: $0.element.turn, by: $0.element.by) }
    }

    /// By task: every file of the home's task folders, whether or not the conversation named it, and every file the conversation named; a file's time
    /// is the newer of its last mention and its last change. Oldest first.
    public static func taskDocuments(named: [DocFiles.Entry], documents: [String: DocumentRef], leader: Leader, machine: String?) -> [DocFiles.Entry] {
        var seen = Set<String>()
        var list = named.map { e -> DocFiles.Entry in
            seen.insert(e.id)
            return DocFiles.Entry(doc: e.doc, at: max(e.at, e.doc.mtime), turn: e.turn, by: e.doc.mtime > e.at ? "changed" : "named")
        }
        let root = leader.dir + "/data/"
        for id in documents.keys.sorted() {
            guard let d = documents[id], !seen.contains(d.id), DocBrowse.machine(ofID: d.id) == machine, d.dir.hasPrefix(root) else { continue }
            list.append(DocFiles.Entry(doc: d, at: d.mtime, by: "changed"))
        }
        let sorted = list.enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset }.map(\.element)
        return numbered(sorted)
    }

    public struct TaskGroup: Equatable {
        public let key: String
        /// Nil for the files in no task folder.
        public let task: Task?
        public let files: [DocFiles.Entry]
        public let at: Double
    }

    public static let other = "\u{00B7}other"

    /// Each task with a file in the entries is a group, the one with the newest file first; the files in no task are one last group.
    public static func taskGroups(_ entries: [DocFiles.Entry], leader: Leader, machine: String?) -> [TaskGroup] {
        var byTask: [String: [DocFiles.Entry]] = [:]
        for e in entries { byTask[taskID(of: e.doc, leader: leader, machine: machine) ?? other, default: []].append(e) }
        let groups = byTask.map { key, files -> TaskGroup in
            let sorted = files.sorted(by: recent)
            return TaskGroup(key: key, task: key == other ? nil : task(key, leader: leader), files: sorted, at: sorted[0].at)
        }
        return groups.sorted {
            if ($0.task == nil) != ($1.task == nil) { return $1.task == nil }
            return $0.at != $1.at ? $0.at > $1.at : $0.key < $1.key
        }
    }

    // MARK: The list

    /// A group of the list, by folder or by task, as it is drawn.
    public struct Group: Equatable, Identifiable, Sendable {
        public let key: String
        public let title: String
        /// The line under the title.
        public let line: String
        /// A task's id, drawn after where it stands.
        public let taskID: String
        /// The task is in flight.
        public let live: Bool
        public let help: String
        /// The word of the group in the document picker.
        public let pickerTitle: String
        /// A group of files that are each alone or in no task: each row says its own folder.
        public let loose: Bool
        public let byTask: Bool
        public let files: [DocFiles.Entry]
        public let at: Double
        public var id: String { key }
    }

    public static func folderGroups(_ entries: [DocFiles.Entry]) -> [Group] {
        DocFiles.groups(entries).map { g in
            if g.single {
                return Group(key: g.key, title: "Single files", line: "one file from each of its own folders", taskID: "", live: false, help: "",
                             pickerTitle: "Single files \u{00B7} \(g.files.count)", loose: true, byTask: false, files: g.files, at: g.at)
            }
            let dir = g.dir ?? ""
            return Group(key: g.key, title: DocFiles.title(dir), line: DocFiles.above(dir, max: 90), taskID: "", live: false, help: dir,
                         pickerTitle: "\(DocFiles.title(dir)) \u{00B7} \(DocFiles.above(dir, max: 34))", loose: false, byTask: false, files: g.files, at: g.at)
        }
    }

    public static func groupsByTask(_ entries: [DocFiles.Entry], leader: Leader, machine: String?) -> [Group] {
        taskGroups(entries, leader: leader, machine: machine).map { g in
            guard let t = g.task else {
                return Group(key: g.key, title: "Other files", line: "files in no task folder", taskID: "", live: false, help: "",
                             pickerTitle: "Other files \u{00B7} \(g.files.count)", loose: true, byTask: true, files: g.files, at: g.at)
            }
            let stands = (t.known ? (t.state.isEmpty ? "no state" : t.state) : "not in the backlog") + (t.more > 0 ? " \u{00B7} \(t.more) more not listed" : "")
            return Group(key: g.key, title: t.title, line: stands, taskID: t.id, live: t.state == "In flight",
                         help: t.id + (t.known ? (t.state.isEmpty ? "" : " \u{00B7} " + t.state) : " \u{00B7} not in the backlog"),
                         pickerTitle: "\(BarPointer.clip(t.title, 60)) \u{00B7} \(t.id)", loose: false, byTask: true, files: g.files, at: g.at)
        }
    }

    /// What a row's second line adds to its time in a group: where the file is, when the group does not say.
    public static func place(_ e: DocFiles.Entry, in g: Group, leader: Leader?) -> String {
        if g.byTask && !g.loose { return inside(e.doc.dir, leader: leader) }
        return g.loose ? DocFiles.tail(e.doc.dir, max: 28) : ""
    }

    /// A row's second line.
    public static func rowLine(_ e: DocFiles.Entry, place: String, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        "\(e.by) \(listedTime(e.at, now: now, timeZone: timeZone))" + (place.isEmpty ? "" : " \u{00B7} " + place)
    }

    /// A file's words in the document picker.
    public static func pickerName(_ e: DocFiles.Entry, in g: Group, leader: Leader?) -> String {
        let name = DocFiles.displayName(e.doc)
        if g.loose { return "\(name) \u{00B7} \(DocFiles.tail(e.doc.dir, max: 30))" }
        let sub = g.byTask ? inside(e.doc.dir, leader: leader) : ""
        return sub.isEmpty ? name : "\(name) \u{00B7} \(sub)"
    }

    /// What the header's picker holds when the list is too long for a menu of every file (ROADMAP N275): SwiftUI builds every entry of a menu, those of
    /// its submenus too, at each press, and 24,058 of them held the app for seconds. Such a menu has the files of the group on screen and the other
    /// groups, each of which opens its newest file; every file stays in the list.
    public struct ShortPicker: Equatable {
        /// The group of the file on screen, and the files of it the menu holds: the newest, and the file on screen.
        public let home: Group?
        public let files: [DocFiles.Entry]
        /// The other groups: the first ones in the list's order, and the single files or the files in no task.
        public let others: [Group]
    }

    /// The longest list whose menu holds every file, and how many files and other groups a shorter menu holds.
    public static let pickerWhole = 1_000, pickerFiles = 400, pickerGroups = 100

    /// Nil while the list is short enough for a menu of every file. `home`: the key of the group of `current`.
    public static func shortPicker(_ groups: [Group], count: Int, current: String?, home: String?) -> ShortPicker? {
        guard count > pickerWhole else { return nil }
        let group = groups.first { $0.key == home }
        var files = Array(group?.files.prefix(pickerFiles) ?? [])
        if !files.contains(where: { $0.id == current }), let own = group?.files.first(where: { $0.id == current }) { files.append(own) }
        var others = Array(groups.lazy.filter { $0.key != home }.prefix(pickerGroups))
        // The single files, and the files in no task, are the last group: it stays in the menu however many groups come before it.
        if others.count == pickerGroups, let last = groups.last, last.loose, last.key != home { others[pickerGroups - 1] = last }
        return ShortPicker(home: group, files: files, others: others)
    }

    /// The words of a short menu: over the other groups, and its last line.
    public static func pickerOthers(byTask: Bool) -> String { "Newest file of another " + (byTask ? "task" : "folder") }
    public static func pickerRest(_ files: Int) -> String { "All \(files) files are in the list" }

    /// Which groups start open: the newest (where the list has room beside the file) and the one holding `current`.
    public static func opened(_ groups: [Group], current: String?, wide: Bool) -> Set<String> {
        var open = Set<String>()
        if wide, let first = groups.first { open.insert(first.key) }
        if let current, let home = groups.first(where: { $0.files.contains { $0.id == current } }) { open.insert(home.key) }
        return open
    }

    // MARK: Types and find

    public static func counts(_ entries: [DocFiles.Entry]) -> [FileType: Int] {
        var n: [FileType: Int] = [:]
        for e in entries { n[type(of: e.doc), default: 0] += 1 }
        return n
    }

    public struct TypeButton: Equatable, Identifiable, Sendable {
        /// Nil is All.
        public let type: FileType?
        public let label: String
        public let count: Int
        public var id: String { type?.rawValue ?? "all" }
    }

    /// The type buttons; none when the files are of one type.
    public static func typeButtons(_ entries: [DocFiles.Entry]) -> [TypeButton] {
        let n = counts(entries)
        let present = FileType.allCases.filter { (n[$0] ?? 0) > 0 }
        guard present.count >= 2 else { return [] }
        return [TypeButton(type: nil, label: "All", count: entries.count)] + present.map { TypeButton(type: $0, label: $0.label, count: n[$0] ?? 0) }
    }

    public static func narrowing(query: String, type: FileType?) -> Bool { !DocFiles.words(query).isEmpty || type != nil }

    /// The entries a query and a type leave, newest first: every word is in the file's name, its folder or the `extra` words, in any order.
    public static func find(_ entries: [DocFiles.Entry], query: String, type: FileType?, extra: ((DocumentRef) -> String)? = nil) -> [DocFiles.Entry] {
        let words = DocFiles.words(query)
        return entries.filter { matches($0.doc, text: findText($0.doc, extra: extra?($0.doc)), words: words, type: type) }.sorted(by: recent)
    }

    /// The words of a file that a find looks in, lowered.
    static func findText(_ d: DocumentRef, extra: String? = nil) -> String {
        var text = d.name + " " + d.dir
        if let extra { text += " " + extra }
        return text.lowercased()
    }

    /// Whether a find leaves this file: it is of the type, and every word is in its `findText`.
    static func matches(_ d: DocumentRef, text: @autoclosure () -> String, words: [String], type: FileType?) -> Bool {
        if let type, kind(of: d) != type.rawValue { return false }
        if words.isEmpty { return true }
        let text = text()
        return words.allSatisfy { text.contains($0) }
    }

    /// The line over the list when nothing narrows it.
    public static func countLine(files: Int, groups: [Group], byTask: Bool) -> String {
        guard byTask else { return "\(files) files in \(groups.count) \(groups.count == 1 ? "group" : "groups")" }
        let tasks = groups.filter { !$0.loose }.count
        return "\(files) files in \(tasks) \(tasks == 1 ? "task" : "tasks")" + (groups.first(where: \.loose).map { ", \($0.files.count) in no task" } ?? "")
    }

    // MARK: Files > Folder

    /// The folder a file is in, from its full path; empty for a record with none.
    public static func folder(of path: String) -> String {
        guard path.hasPrefix("/"), let at = path.lastIndex(of: "/"), at != path.startIndex else { return "" }
        return String(path[..<at])
    }

    public static func join(_ dir: String, _ name: String) -> String {
        var d = dir
        while d.hasSuffix("/") { d.removeLast() }
        return d + "/" + name
    }

    public static func upLabel(parent: String, parentName: String) -> String { "Go up to " + (parentName.isEmpty ? parent : parentName) }

    /// A row of a folder: what it is, its full path, and whether it is the file on screen.
    public struct FolderRow: Equatable, Identifiable {
        public let name: String
        public let kind: String
        public let path: String
        public let size: Int
        public let mtime: Double
        public let current: Bool
        public var id: String { path }
        public var isDirectory: Bool { kind == "dir" }
    }

    public static func folderRows(_ listing: FolderListing, current: String?) -> [FolderRow] {
        listing.entries.map { e in
            let path = join(listing.path, e.name)
            return FolderRow(name: e.name, kind: e.kind, path: path, size: e.size, mtime: e.mtime, current: e.kind != "dir" && path == current)
        }
    }

    /// The row that goes up a level; nil at the top of what the reader lists.
    public static func upRow(_ listing: FolderListing?) -> (path: String, label: String)? {
        guard let listing, !listing.parent.isEmpty else { return nil }
        return (listing.parent, upLabel(parent: listing.parent, parentName: listing.parentName))
    }

    /// A file's second line in a folder: when it changed and its size.
    public static func folderFileLine(mtime: Double, size: Int, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        [mtime > 0 ? "changed \(listedTime(mtime, now: now, timeZone: timeZone))" : "", roundedSize(size)].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    /// The folder's path as the line above the rows writes it: with a closing slash.
    public static func folderLine(shown: String, path: String) -> String {
        if shown == "/" { return shown }
        var s = shown.isEmpty ? path : shown
        if shown != "~" { while s.hasSuffix("/") { s.removeLast() } }
        return s + "/"
    }

    public static func folderCount(folders: Int, files: Int, truncated: Bool) -> String {
        if folders + files == 0 { return "Nothing in this folder" }
        let part = { (n: Int, one: String, many: String) in n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
        return [part(folders, "folder", "folders"), part(files, "file", "files")].compactMap { $0 }.joined(separator: ", ") + (truncated ? " shown, there are more" : "")
    }

    /// The most the server takes of a search.
    public static let findMaxLetters = 80, findMaxWords = 5

    public struct FindInput: Equatable {
        public let run: Bool
        public let text: String
        public let hint: String
    }

    /// What the folder's search box has to run: nothing typed is no search; more than the server takes is a hint and no request.
    public static func findInput(_ typed: String) -> FindInput {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return FindInput(run: false, text: "", hint: "") }
        if text.utf16.count > findMaxLetters || text.split(whereSeparator: \.isWhitespace).count > findMaxWords {
            return FindInput(run: false, text: text, hint: "Use at most \(findMaxWords) words and \(findMaxLetters) letters.")
        }
        return FindInput(run: true, text: text, hint: "")
    }

    /// The folder a path is in; empty for the root or a path with no slash.
    public static func parent(of path: String) -> String {
        var stripped = Substring(path)
        while stripped.hasSuffix("/") { stripped = stripped.dropLast() }
        guard let at = stripped.lastIndex(of: "/") else { return "" }
        if at != stripped.startIndex { return String(path[..<at]) }
        return path.count > 1 ? "/" : ""
    }

    public static func foundWhere(_ place: String) -> String { place.isEmpty ? "in this folder" : place }

    public static func findCount(_ n: Int, truncated: Bool) -> String {
        n == 0 ? "" : "\(n) \(n == 1 ? "match" : "matches")" + (truncated ? " shown, there are more" : "")
    }

    public static let findPartial = "This folder is very big, so only part of it was searched. Add more of the name, or go into a smaller folder."

    public static func findEmpty(_ text: String, folder: String) -> String { "Nothing is named \u{201C}\(text)\u{201D} under \(folder.isEmpty ? "this folder" : folder)." }

    public static func findPlaceholder(_ name: String) -> String { name.isEmpty ? "Search this folder" : "Search inside \(name)" }

    /// The pinned folders whose name has every word typed, in the order they were pinned.
    public static func pinMatches(_ pins: [FolderPin], typed: String) -> [FolderPin] {
        let words = DocFiles.words(typed)
        return words.isEmpty ? pins : pins.filter { p in let name = p.name.lowercased(); return words.allSatisfy { name.contains($0) } }
    }

    public static func pinNote(state: String) -> String {
        if state == "gone" { return "Not there any more" }
        if state == "blocked" { return "The reader cannot open this folder" }
        return ""
    }

    /// Whether a tap opens a pinned folder: one that is gone or blocked can only be unpinned.
    public static func pinOpens(state: String) -> Bool { state != "gone" && state != "blocked" }

    public struct PinRow: Equatable, Identifiable {
        public let pin: FolderPin
        public let note: String
        public let opens: Bool
        /// It is the folder on screen.
        public let current: Bool
        public var id: String { pin.id }
    }

    public static func pinRows(_ pins: [FolderPin], here: String) -> [PinRow] {
        pins.map { PinRow(pin: $0, note: pinNote(state: $0.state), opens: pinOpens(state: $0.state), current: $0.path == here) }
    }

    public static func pinLabel(pinned: Bool) -> String { pinned ? "Unpin this folder" : "Pin this folder" }

    /// The last part of a folder's path.
    public static func folderName(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
}
