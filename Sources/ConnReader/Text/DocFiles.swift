// The rules of the file chips (slice D5, ROADMAP N139) and what the Documents list is built from. The grouping, titles and marks are the reader
// page's own (`setup/transcript-reader/prototype/docfiles.js`, with its test cases in `DocFilesTests`); what is added here is what the native reader
// decides: which files get a chip, the list's entries from a conversation's turns, and the name rule for the system's opener. Pure: Foundation only,
// macOS and iOS.
import Foundation

/// What the app opens a document with: the Editor (text of any kind the Editor takes), or the system's default app (an HTML page, a picture).
public enum DocKind: String, Equatable, Sendable { case text, html, image }

public enum DocFiles {
    // MARK: Kinds, marks and names

    /// How a file is opened, from the record's `kind`: markdown has none (or `md`), the page's `code` and `text` are text too. A `note` (a file the
    /// reader would not show: binary, big, or one that may hold secrets) and a kind nobody knows are never offered, so a click cannot open them.
    public static func kind(of d: DocumentRef) -> DocKind? {
        switch d.kind {
        case "", "md", "code", "text": return .text
        case "html": return .html
        case "image": return .image
        default: return nil
        }
    }

    /// The page's marks for a file: a document, a page, a picture.
    public static func mark(_ k: DocKind) -> String {
        switch k { case .text: return "\u{25A4}"; case .html: return "\u{25E7}"; case .image: return "\u{25A3}" }
    }

    /// A control or direction-changing character a file name may hold: shown as a space, so a name cannot break a line or flip the words after it.
    private static let nameBreakers = CharacterSet(charactersIn: "\u{0}"..."\u{1F}").union(CharacterSet(charactersIn: "\u{7F}"..."\u{9F}"))
        .union(CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{2028}\u{2029}"))
    private static func plain(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars { out.unicodeScalars.append(nameBreakers.contains(u) ? " " : u) }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// The name a chip or a row shows: the record's name, else the last part of its path, else "file"; at most `max` characters, cut in the middle so
    /// the extension stays.
    public static func displayName(_ d: DocumentRef, max: Int? = nil) -> String {
        var name = plain(d.name)
        if name.isEmpty { name = plain((d.path as NSString).lastPathComponent) }
        if name.isEmpty { name = "file" }
        guard let max, name.count > max, max > 3 else { return name }
        let tail = (max - 1) * 2 / 5
        return String(name.prefix(max - 1 - tail)) + "\u{2026}" + String(name.suffix(tail))
    }

    // MARK: Chips

    /// The most chips a turn shows before "and N more".
    public static let maxChips = 8

    public struct Chips: Equatable {
        public let shown: [DocumentRef]
        /// How many more the turn names that are not drawn.
        public let more: Int
        public var isEmpty: Bool { shown.isEmpty }
    }

    /// The chips of a turn's files, in the builder's order: those the app opens and whose id the reader's own link can carry (`ReaderAction.turn`'s
    /// argument rule), once each; the first `maxChips` are drawn and the rest are counted.
    public static func chips(_ docs: [DocumentRef]) -> Chips {
        var seen = Set<String>()
        var offered: [DocumentRef] = []
        for d in docs where kind(of: d) != nil && ReaderAction.validTurnArg(d.id) && seen.insert(d.id).inserted { offered.append(d) }
        return Chips(shown: Array(offered.prefix(maxChips)), more: max(0, offered.count - maxChips))
    }

    // MARK: The list's entries

    /// One file of the list: the record, when a message or reply last named it, and its place among the named files (0 is the oldest named).
    public struct Entry: Equatable, Sendable, Identifiable {
        public let doc: DocumentRef
        public let at: Double
        public let order: Int
        /// The id of the turn that last named it; nil for a file no turn named (a task folder's, or one opened from a folder).
        public let turn: String?
        /// The word before its time in the Documents list (the page's `by`): `named`, `changed` or `opened`.
        public let by: String
        public var id: String { doc.id }
        public init(doc: DocumentRef, at: Double = 0, order: Int = 0, turn: String? = nil, by: String = "named") {
            self.doc = doc; self.at = at; self.order = order; self.turn = turn; self.by = by
        }
    }

    /// The files a conversation's messages and replies name (the page's `sessionDocuments`), oldest named first: a file named again moves to its newest
    /// place and takes that turn's time (a message's, or a reply's, which falls back to the turn's own). A file the reader does not show is listed
    /// too, and says why when it is opened.
    public static func entries(from turns: [Turn]) -> [Entry] {
        var latest: [String: (doc: DocumentRef, at: Double, seq: Int, turn: String)] = [:]
        var seq = 0
        func note(_ docs: [DocumentRef], at: Double, turn: String) {
            for d in docs { latest[d.id] = (d, at, seq, turn); seq += 1 }
        }
        for t in turns {
            note(t.inputDocuments, at: t.at ?? 0, turn: t.uid)
            note(t.documents, at: (t.replyAt ?? 0) > 0 ? t.replyAt! : (t.at ?? 0), turn: t.uid)
        }
        return latest.values.sorted { $0.seq < $1.seq }.enumerated().map { Entry(doc: $0.element.doc, at: $0.element.at, order: $0.offset, turn: $0.element.turn) }
    }

    // MARK: Folders: titles and paths (docfiles.js)

    /// The key of the group that holds the files that are alone in their folder.
    public static let single = "\u{00B7}single"

    private static func segments(_ dir: String) -> [String] {
        var s = dir
        if s == "~" { s = "" } else if s.hasPrefix("~/") { s.removeFirst(2) }
        return s.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }
    }

    /// A folder named for what it holds says little by itself (three conversations each have a "context"), so it keeps its parent.
    private static let genericNames: Set<String> = ["context", "data", "handoffs", "docs", "src", "planning", "assets", "reviews", "prds", "prototypes", "demo", "notes", "reports", "baseline", "firstmate"]
    private static func generic(_ segs: [String]) -> Bool { segs.count > 1 && genericNames.contains(segs[segs.count - 1].lowercased()) }

    /// A task's worktree is deep and says the same thing every time: `~/.treehouse/<home>/<n>/` shows as `~/…/`.
    static func shorten(_ dir: String) -> String { dir.replacingOccurrences(of: #"^~/\.treehouse/[^/]+/\d+/"#, with: "~/\u{2026}/", options: .regularExpression) }

    /// Counted as the page counts (UTF-16 units): a path with an emoji is cut where the page cuts it.
    private static func clipLeft(_ text: String, _ max: Int) -> String {
        text.utf16.count > max ? "\u{2026}" + String(decoding: text.utf16.suffix(max - 1), as: UTF16.self) : text
    }
    private static func root(_ dir: String) -> String { dir.hasPrefix("~") ? "~" : "" }

    /// The folder's own name: what a group is called.
    public static func title(_ dir: String) -> String {
        let segs = segments(dir)
        if segs.isEmpty { return root(dir).isEmpty ? "/" : root(dir) }
        return generic(segs) ? segs[segs.count - 2] + "/" + segs[segs.count - 1] : segs[segs.count - 1]
    }

    /// The folders above the one `title` names, clipped from the left to `max` characters: what tells two folders with one name apart.
    public static func above(_ dir: String, max: Int = 40) -> String {
        let segs = segments(dir)
        let up = segs.prefix(Swift.max(0, segs.count - (generic(segs) ? 2 : 1)))
        return clipLeft(shorten(root(dir) + "/" + up.joined(separator: "/")), max)
    }

    /// Where a file is, clipped from the left (the end of a path is the part that tells folders apart).
    public static func tail(_ dir: String, max: Int = 44) -> String { clipLeft(shorten(dir), max) }

    // MARK: Groups and marks

    public struct Group: Equatable, Identifiable {
        /// The folder, or `single`.
        public let key: String
        public let dir: String?
        public let single: Bool
        public let files: [Entry]
        /// When the group's newest file was named.
        public let at: Double
        public var id: String { key }
    }

    /// Newest named first; files named at the same time keep the later-named first.
    private static func recent(_ a: Entry, _ b: Entry) -> Bool { a.at != b.at ? a.at > b.at : a.order > b.order }

    /// The entries' folders, as groups: a folder with two or more of the entries is a group named by the folder, newest group first; a file alone in its
    /// folder joins one last group, "Single files". Within a group the newest-named file is first.
    public static func groups(_ entries: [Entry]) -> [Group] {
        var order: [String] = []
        var byDir: [String: [Entry]] = [:]
        for e in entries {
            if byDir[e.doc.dir] == nil { order.append(e.doc.dir) }
            byDir[e.doc.dir, default: []].append(e)
        }
        var many: [Group] = []
        var alone: [Entry] = []
        for dir in order {
            let files = byDir[dir]!
            if files.count > 1 { let s = files.sorted(by: recent); many.append(Group(key: dir, dir: dir, single: false, files: s, at: s[0].at)) } else { alone.append(files[0]) }
        }
        many.sort { recent($0.files[0], $1.files[0]) }
        guard !alone.isEmpty else { return many }
        let s = alone.sorted(by: recent)
        return many + [Group(key: single, dir: nil, single: true, files: s, at: s[0].at)]
    }

    public static func words(_ query: String) -> [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Where the query's words are in `text`, as UTF-16 ranges that do not overlap, in order: the list marks them. None when lowering the text changes
    /// its length (a letter that lowers to two characters moves every offset after it): no marks rather than wrong ones.
    public static func marks(_ text: String, query: String) -> [Range<Int>] {
        let ws = words(query)
        let low = text.lowercased()
        guard !ws.isEmpty, low.utf16.count == text.utf16.count else { return [] }
        let ns = low as NSString
        var hits: [Range<Int>] = []
        for w in ws {
            var from = 0
            while from < ns.length {
                let r = ns.range(of: w, options: [], range: NSRange(location: from, length: ns.length - from))
                if r.location == NSNotFound { break }
                hits.append(r.location..<(r.location + r.length))
                from = r.location + Swift.max(1, r.length)
            }
        }
        hits.sort { $0.lowerBound != $1.lowerBound ? $0.lowerBound < $1.lowerBound : $0.upperBound > $1.upperBound }
        var out: [Range<Int>] = []
        for h in hits {
            if let last = out.last, h.lowerBound <= last.upperBound { out[out.count - 1] = last.lowerBound..<Swift.max(last.upperBound, h.upperBound) } else { out.append(h) }
        }
        return out
    }

    // MARK: The system's opener

    /// Whether a name fits what the record says it is, for a file the system opens: an HTML page ends in `.htm` or `.html`, a picture in one of the
    /// picture endings the builder lists (`.png`, `.jpg`, `.jpeg`, `.gif`, `.webp`, `.svg`). The path comes from reader data, so a record that calls a
    /// script or an app something else is never handed to the system. A text kind is the Editor's, never the system's.
    public static func systemOpens(path: String, kind: DocKind) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        switch kind {
        case .html: return ["htm", "html"].contains(ext)
        case .image: return ["png", "jpg", "jpeg", "gif", "webp", "svg"].contains(ext)
        case .text: return false
        }
    }
}
