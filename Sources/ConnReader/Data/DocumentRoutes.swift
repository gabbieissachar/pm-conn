// The reader's file routes (parity slice Q10): what is asked (`DocumentRequest`) and what comes back, read as leniently as the rest of the reader's
// JSON. The routes are the reader's own (`setup/transcript-reader/api.js`): `md-open`, `text-open`, `image-open`, `dir-open`, `dir-list`,
// `dir-find` and `folder-pins`. Each checks the file or folder again on the server, so nothing here decides what may be read. `DocumentSource.swift`
// sends them. Pure: Foundation only, macOS and iOS.
import Foundation

/// One request. A file is named by the id the conversation's list (or `dir-open`) gave it, a folder by its full path (`~` alone is the machine's home);
/// `machine` is a linked machine's id, for its folders.
public enum DocumentRequest: Equatable, Sendable {
    case markdown(id: String)
    case sourceText(id: String)
    case picture(id: String)
    case openFile(path: String, machine: String?)
    case list(path: String, machine: String?)
    case find(path: String, query: String, machine: String?)
    case pins
    case changePin(add: Bool, path: String, machine: String?)

    public var route: String {
        switch self {
        case .markdown: return "md-open"
        case .sourceText: return "text-open"
        case .picture: return "image-open"
        case .openFile: return "dir-open"
        case .list: return "dir-list"
        case .find: return "dir-find"
        case .pins, .changePin: return "folder-pins"
        }
    }

    /// The JSON body; nil for the one GET (the pinned folders).
    public var body: [String: String]? {
        func at(_ fields: [String: String], _ machine: String?) -> [String: String] {
            guard let machine, !machine.isEmpty else { return fields }
            return fields.merging(["machine": machine]) { a, _ in a }
        }
        switch self {
        case .markdown(let id), .sourceText(let id), .picture(let id): return ["id": id]
        case .openFile(let path, let machine), .list(let path, let machine): return at(["path": path], machine)
        case .find(let path, let query, let machine): return at(["path": path, "q": query], machine)
        case .pins: return nil
        case .changePin(let add, let path, let machine): return at(["op": add ? "add" : "remove", "path": path], machine)
        }
    }

    /// Changing the pinned folders is the one request here that writes; it follows the reader's writes switch.
    public var writes: Bool { if case .changePin = self { return true } else { return false } }
}

/// The reader said no: its code (`not_listed`, `gone`, `secret`, `outside`, `too_big`, `unresponsive`, ...) and its own words, which are shown.
public struct DocumentRefusal: Error, Equatable {
    public let code: String
    public let message: String
    public init(code: String, message: String) { self.code = code; self.message = message }
}

// MARK: Replies

/// A pinned folder, as the reader names it; `machine` is set for a pin of a linked machine.
public struct FolderPin: Equatable, Sendable, Identifiable {
    public let path: String
    public let name: String
    public let shown: String
    public let state: String
    public let machine: String?
    public var id: String { (machine ?? "") + ":" + path }
    public init(path: String, name: String = "", shown: String = "", state: String = "ok", machine: String? = nil) {
        self.path = path; self.name = name.isEmpty ? DocBrowse.folderName(path) : name; self.shown = shown.isEmpty ? path : shown; self.state = state; self.machine = machine
    }
}

public struct FolderPins: Equatable, Sendable {
    public let rev: Int
    public let pins: [FolderPin]
    public init(rev: Int = 0, pins: [FolderPin] = []) { self.rev = rev; self.pins = pins }
}

/// One entry of a folder or one match of a search. `kind` is `dir`, a file type, `binary` or `secret`.
public struct FolderEntry: Equatable, Sendable {
    public let name: String
    public let kind: String
    public let size: Int
    public let mtime: Double
    public init(name: String, kind: String, size: Int = 0, mtime: Double = 0) { self.name = name; self.kind = kind; self.size = size; self.mtime = mtime }
}

public struct FolderListing: Equatable, Sendable {
    public let path: String
    public let shown: String
    public let name: String
    /// Empty at the top of what the reader lists.
    public let parent: String
    public let parentName: String
    public let entries: [FolderEntry]
    public let truncated: Bool
    public init(path: String, shown: String = "", name: String = "", parent: String = "", parentName: String = "", entries: [FolderEntry] = [], truncated: Bool = false) {
        self.path = path; self.shown = shown; self.name = name; self.parent = parent; self.parentName = parentName; self.entries = entries; self.truncated = truncated
    }
    public var folders: Int { entries.filter { $0.kind == "dir" }.count }
    public var files: Int { entries.count - folders }
}

public struct FolderMatch: Equatable, Sendable {
    public let name: String
    public let kind: String
    public let path: String
    /// The folders between the folder searched and the match; empty when it is directly in it.
    public let place: String
    public init(name: String, kind: String, path: String, place: String = "") { self.name = name; self.kind = kind; self.path = path; self.place = place }
}

public struct FolderSearch: Equatable, Sendable {
    public let path: String
    public let query: String
    public let results: [FolderMatch]
    public let truncated: Bool
    public let partial: Bool
    public init(path: String, query: String = "", results: [FolderMatch] = [], truncated: Bool = false, partial: Bool = false) {
        self.path = path; self.query = query; self.results = results; self.truncated = truncated; self.partial = partial
    }
}

/// What a file holds: the text of a markdown file, or of a code or text file (`kind`), or a note saying why it is not shown (`why`, `limit`).
public struct FileContents: Equatable, Sendable {
    public let kind: String
    public let text: String
    public let lang: String
    public let label: String
    public let why: String
    public let limit: Int
    public let size: Int
    public let mtime: Double
    public init(kind: String = "md", text: String = "", lang: String = "", label: String = "", why: String = "", limit: Int = 0, size: Int = 0, mtime: Double = 0) {
        self.kind = kind; self.text = text; self.lang = lang; self.label = label; self.why = why; self.limit = limit; self.size = size; self.mtime = mtime
    }
}

/// Where the reader serves a picture for a while.
public struct FileAddress: Equatable, Sendable {
    public let path: String
    public let name: String
    public let size: Int
    public let mtime: Double
    public init(path: String, name: String = "", size: Int = 0, mtime: Double = 0) { self.path = path; self.name = name; self.size = size; self.mtime = mtime }

    /// The reader's own served-file address and nothing else: its prefix, its key, and the file's name as the server encodes one.
    public static func valid(_ path: String) -> Bool {
        guard path.range(of: "^/api/transcript-reader/html/[A-Za-z0-9_-]{16,64}/[A-Za-z0-9._~!*'()%-]{1,1024}\\z", options: .regularExpression) != nil else { return false }
        let name = path.split(separator: "/").last.map { $0.lowercased() } ?? ""
        return ![".", "..", "%2e", "%2e%2e", ".%2e", "%2e."].contains(name) && !name.contains("%2f") && !name.contains("%5c")
    }
}

enum DocumentReplies {
    private struct Status: Decodable { let status: LooseString?; let code: LooseString?; let message: LooseString? }

    /// The reply as `T`, only when the reader says it is good; a refusal throws with the reader's words.
    private static func body<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let status = try? JSONDecoder().decode(Status.self, from: data)
        guard status?.status?.value == "ok" else {
            throw DocumentRefusal(code: status?.code?.value ?? "error", message: status?.message?.value ?? "")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct Entry: Decodable { let name: LooseString?; let kind: LooseString?; let path: LooseString?; let `where`: LooseString?; let size: LooseInt?; let mtime: LooseDouble? }
    private struct Pin: Decodable { let path: LooseString?; let name: LooseString?; let shown: LooseString?; let state: LooseString?; let machine: LooseString? }
    private struct Pins: Decodable { let rev: LooseInt?; let pins: Lenient<[Lenient<Pin>]>? }
    private struct Listing: Decodable {
        let path: LooseString?; let shown: LooseString?; let name: LooseString?; let parent: LooseString?; let parent_name: LooseString?
        let entries: Lenient<[Lenient<Entry>]>?; let truncated: LooseBool?
    }
    private struct Search: Decodable { let path: LooseString?; let q: LooseString?; let results: Lenient<[Lenient<Entry>]>?; let truncated: LooseBool?; let partial: LooseBool? }
    private struct Opened: Decodable {
        let id: LooseString?; let name: LooseString?; let path: LooseString?; let dir: LooseString?; let size: LooseInt?; let mtime: LooseDouble?
        let kind: LooseString?; let why: LooseString?
    }
    private struct Contents: Decodable {
        let kind: LooseString?; let text: LooseString?; let lang: LooseString?; let label: LooseString?; let why: LooseString?; let limit: LooseInt?
        let size: LooseInt?; let mtime: LooseDouble?
    }
    private struct Address: Decodable { let url: LooseString?; let name: LooseString?; let size: LooseInt?; let mtime: LooseDouble? }

    /// A reply's optional text, empty when it is missing or `null`.
    private static func s(_ v: LooseString?) -> String { v?.value ?? "" }

    static func pins(_ data: Data) throws -> FolderPins {
        let r = try body(Pins.self, data)
        let pins = (r.pins?.value ?? []).compactMap { l -> FolderPin? in
            guard let p = l.value, !s(p.path).isEmpty else { return nil }
            let machine = s(p.machine)
            return FolderPin(path: s(p.path), name: s(p.name), shown: s(p.shown), state: s(p.state), machine: machine.isEmpty ? nil : machine)
        }
        return FolderPins(rev: r.rev?.value ?? 0, pins: pins)
    }

    static func listing(_ data: Data) throws -> FolderListing {
        let r = try body(Listing.self, data)
        let entries = (r.entries?.value ?? []).compactMap { l -> FolderEntry? in
            guard let e = l.value, !s(e.name).isEmpty else { return nil }
            return FolderEntry(name: s(e.name), kind: s(e.kind), size: max(0, e.size?.value ?? 0), mtime: e.mtime?.value ?? 0)
        }
        guard !s(r.path).isEmpty else { throw DocumentRefusal(code: "error", message: "") }
        return FolderListing(path: s(r.path), shown: s(r.shown), name: s(r.name), parent: s(r.parent), parentName: s(r.parent_name), entries: entries, truncated: r.truncated?.value ?? false)
    }

    static func search(_ data: Data) throws -> FolderSearch {
        let r = try body(Search.self, data)
        let results = (r.results?.value ?? []).compactMap { l -> FolderMatch? in
            guard let e = l.value, !s(e.path).isEmpty else { return nil }
            return FolderMatch(name: s(e.name), kind: s(e.kind), path: s(e.path), place: s(e.where))
        }
        return FolderSearch(path: s(r.path), query: s(r.q), results: results, truncated: r.truncated?.value ?? false, partial: r.partial?.value ?? false)
    }

    /// A file chosen in a folder, as a record of the list.
    static func openedFile(_ data: Data) throws -> DocumentRef {
        let r = try body(Opened.self, data)
        guard !s(r.id).isEmpty else { throw DocumentRefusal(code: "error", message: "") }
        return DocumentRef(id: s(r.id), name: s(r.name), path: s(r.path), dir: s(r.dir), kind: s(r.kind), size: max(0, r.size?.value ?? 0), mtime: r.mtime?.value ?? 0, why: s(r.why))
    }

    /// `markdown` is for `md-open`, whose reply names no kind.
    static func contents(_ data: Data, markdown: Bool) throws -> FileContents {
        let r = try body(Contents.self, data)
        return FileContents(kind: markdown ? "md" : s(r.kind), text: s(r.text), lang: s(r.lang), label: s(r.label), why: s(r.why), limit: max(0, r.limit?.value ?? 0),
                            size: max(0, r.size?.value ?? 0), mtime: r.mtime?.value ?? 0)
    }

    static func address(_ data: Data) throws -> FileAddress {
        let r = try body(Address.self, data)
        guard FileAddress.valid(s(r.url)) else { throw DocumentRefusal(code: "error", message: "") }
        return FileAddress(path: s(r.url), name: s(r.name), size: max(0, r.size?.value ?? 0), mtime: r.mtime?.value ?? 0)
    }
}
