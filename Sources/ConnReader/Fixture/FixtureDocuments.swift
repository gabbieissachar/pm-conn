// Made-up files for the Documents view (parity slice Q10): a folder tree under `/example/files` (the files slice D5's conversation names, and a few more),
// answered in the reader's own shapes, with pinned folders kept in memory. The app's test mode, the phone app's made-up data and the tests read it.
// Every name and text is invented, and nothing is read from disk. Pure: Foundation only, macOS and iOS.
import Foundation

public final class FixtureDocuments: @unchecked Sendable {
    public static let root = FakeReaderData.filesFolder
    /// Files the tree has beside the conversation's own.
    public static let code = root + "/code/build.swift", notes = root + "/code/notes.txt", locked = root + "/code/sealed.bin", huge = root + "/code/trace.log"

    private let lock = NSLock()
    private var pins: [String] = [FixtureDocuments.root + "/notes", FixtureDocuments.root + "/moved"]
    private var rev = 1

    public init() {}

    private struct File { let id: String; let path: String; let kind: String; let size: Int; let mtime: Double }

    private static let when = 1_796_000_000.0

    private static let files: [File] = {
        let listed = FakeReaderData.filesDocuments(folder: root).values.compactMap { record -> File? in
            guard let id = record["id"] as? String, let path = record["path"] as? String, id != FakeReaderData.FileID.gone, id != FakeReaderData.FileID.odd else { return nil }
            return File(id: id, path: path, kind: record["kind"] as? String ?? "md", size: record["size"] as? Int ?? 1024, mtime: record["mtime"] as? Double ?? when)
        }
        let extra = [File(id: "fxcode0001", path: code, kind: "code", size: 420, mtime: when + 40), File(id: "fxtext0002", path: notes, kind: "text", size: 96, mtime: when + 41),
                     File(id: "fxlock0003", path: locked, kind: "secret", size: 64, mtime: when + 42), File(id: "fxhuge0004", path: huge, kind: "text", size: 4_194_304, mtime: when + 43)]
        return (listed + extra).sorted { $0.path < $1.path }
    }()

    /// The far conversation's files (`FakeReaderData.farDocuments`): asked by their ids, which carry their machine, and in no folder of this tree.
    private static let farFiles: [File] = FakeReaderData.farDocuments().values.compactMap { record -> File? in
        guard let id = record["id"] as? String, let path = record["path"] as? String else { return nil }
        return File(id: id, path: path, kind: record["kind"] as? String ?? "md", size: record["size"] as? Int ?? 1024, mtime: record["mtime"] as? Double ?? when)
    }

    private static func listed(_ id: String) -> File? { files.first { $0.id == id } ?? farFiles.first { $0.id == id } }

    /// Every folder of the tree, the root among them.
    private static let folders: Set<String> = {
        var out: Set<String> = [root]
        for file in files {
            var folder = DocBrowse.parent(of: file.path)
            while folder.count > root.count { out.insert(folder); folder = DocBrowse.parent(of: folder) }
        }
        return out
    }()

    private static func name(_ path: String) -> String { DocBrowse.folderName(path) }

    private static func shown(_ path: String) -> String { path.hasPrefix(root) ? "~" + path.dropFirst(root.count) : path }

    private static func reply(_ fields: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: fields.merging(["status": "ok"]) { a, _ in a }, options: [.sortedKeys])) ?? Data()
    }

    private static func refusal(_ code: String, _ message: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["status": "error", "code": code, "message": message], options: [.sortedKeys])) ?? Data()
    }

    private static func markdown(_ file: File) -> String {
        let title = name(file.path)
        return """
        # \(title)

        A made-up file for the Documents view.

        ## What it says

        - One point, with `a word of code`.
        - Another point.

        ### A closer look

        | Part | State |
        | --- | --- |
        | list | done |
        | view | open |

        ## Next

        Nothing here is real.
        """
    }

    private static func source(_ file: File) -> (kind: String, text: String, lang: String, label: String) {
        if file.kind == "code" { return ("code", "// A made-up build step.\nlet parts = [\"list\", \"view\"]\nfor part in parts {\n    print(part)\n}\n", "swift", "Swift") }
        return ("text", "A made-up note.\nTwo lines of it.\n", "", "")
    }

    /// The reader's answer to one request.
    public func reply(to request: DocumentRequest) -> Data {
        switch request {
        case .markdown(let id):
            guard let file = Self.listed(id), file.kind == "md" else { return Self.refusal("gone", "That file is gone.") }
            return Self.reply(["text": Self.markdown(file), "size": file.size, "mtime": file.mtime])
        case .sourceText(let id):
            guard let file = Self.listed(id) else { return Self.refusal("not_listed", "That file is not one this page lists.") }
            if file.kind == "secret" { return Self.reply(["kind": "note", "why": "secret", "size": file.size, "mtime": file.mtime]) }
            if file.path == Self.huge { return Self.reply(["kind": "note", "why": "big", "size": file.size, "limit": 2_097_152, "mtime": file.mtime]) }
            if file.kind == "note" { return Self.reply(["kind": "note", "why": "binary", "size": file.size, "mtime": file.mtime]) }
            let source = Self.source(file)
            return Self.reply(["kind": source.kind, "text": source.text, "lang": source.lang, "label": source.label, "size": file.size, "mtime": file.mtime])
        case .picture(let id):
            guard let file = Self.listed(id), file.kind == "image" else { return Self.refusal("gone", "That file is gone.") }
            return Self.reply(["url": "/api/transcript-reader/html/fixtureFixtureFix/" + Self.name(file.path), "name": Self.name(file.path), "size": Self.picture.count, "mtime": file.mtime])
        case .openFile(let path, _):
            guard let file = Self.files.first(where: { $0.path == path }) else { return Self.refusal("gone", "That file is gone.") }
            let kind = file.kind == "secret" ? "note" : file.kind
            return Self.reply(["id": file.id, "name": Self.name(path), "path": path, "dir": DocBrowse.parent(of: path), "size": file.size, "mtime": file.mtime,
                               "kind": kind == "md" ? "" : kind, "why": file.kind == "secret" ? "secret" : ""])
        case .list(let path, _):
            let folder = path == "~" ? Self.root : path
            guard Self.folders.contains(folder) else { return Self.refusal("outside", "That folder cannot be read.") }
            let inside = Self.folders.filter { DocBrowse.parent(of: $0) == folder }.sorted().map { ["name": Self.name($0), "kind": "dir"] as [String: Any] }
            let held = Self.files.filter { DocBrowse.parent(of: $0.path) == folder }.map { ["name": Self.name($0.path), "kind": $0.kind, "size": $0.size, "mtime": $0.mtime] as [String: Any] }
            let top = folder == Self.root
            return Self.reply(["path": folder, "shown": Self.shown(folder), "name": Self.name(folder), "parent": top ? "" : DocBrowse.parent(of: folder),
                               "parent_name": top ? "" : Self.name(DocBrowse.parent(of: folder)), "entries": inside + held, "truncated": false])
        case .find(let path, let query, _):
            let words = DocFiles.words(query)
            let all = Self.folders.map { (path: $0, kind: "dir") } + Self.files.map { (path: $0.path, kind: $0.kind) }
            let results = all.filter { entry in
                entry.path.hasPrefix(path + "/") && words.allSatisfy { Self.name(entry.path).lowercased().contains($0) }
            }.sorted { $0.path < $1.path }.map { entry -> [String: Any] in
                let parent = DocBrowse.parent(of: entry.path)
                return ["name": Self.name(entry.path), "kind": entry.kind, "path": entry.path, "where": parent == path ? "" : String(parent.dropFirst(path.count + 1))]
            }
            return Self.reply(["path": path, "q": query, "results": results, "truncated": false, "partial": false])
        case .pins:
            lock.lock(); defer { lock.unlock() }
            return pinsReply()
        case .changePin(let add, let path, _):
            lock.lock(); defer { lock.unlock() }
            pins.removeAll { $0 == path }
            if add { pins.append(path) }
            rev += 1
            return pinsReply()
        }
    }

    /// The `folder-pins` write, as a stand-in writer receives it.
    public func changePins(_ json: [String: Any]) -> ReaderReply {
        let request = DocumentRequest.changePin(add: json["op"] as? String == "add", path: json["path"] as? String ?? "", machine: json["machine"] as? String)
        return ReaderReply(status: 200, body: reply(to: request))
    }

    private func pinsReply() -> Data {
        Self.reply(["rev": rev, "pins": pins.map { path in
            ["path": path, "name": Self.name(path), "shown": Self.shown(path), "state": Self.folders.contains(path) ? "ok" : "gone"] as [String: Any]
        }])
    }

    /// A picture of 16 by 9 grey pixels.
    public static let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAJCAIAAAC0SDtlAAAAEklEQVR42mOYSSJgGNUwKDQAAHETAkBs16pxAAAAAElFTkSuQmCC") ?? Data()
}

/// A reader source that also serves the made-up files: the index and the objects are `base`'s.
public struct FixtureDocumentSource: ReaderSource, ReaderDocumentSource {
    let base: any ReaderSource
    public let documents: FixtureDocuments

    public init(_ base: any ReaderSource, documents: FixtureDocuments = FixtureDocuments()) { self.base = base; self.documents = documents }

    public func index() async throws -> LiveIndex { try await base.index() }
    public func object(_ path: String) async throws -> Data { try await base.object(path) }
    public func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await base.stepOutputs(conversation: id, machine: machine) }
    public func read(_ request: DocumentRequest) async throws -> Data {
        guard !request.writes else { throw ReaderSourceError.badPath(request.route) }
        return documents.reply(to: request)
    }
    public func served(_ address: FileAddress) async throws -> Data { FixtureDocuments.picture }
}
