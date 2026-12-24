// Where the native reader gets its files: the reader's server (GETs only, the lite page's folder) or a folder laid out the same way
// (fixtures, tests, the iPhone app's made-up data). Nothing here writes anywhere.
import Foundation

public protocol ReaderSource: Sendable {
    /// `index.json`.
    func index() async throws -> LiveIndex
    /// An object the index names (`s/<id>.json`, `n/<id>.json`), as bytes.
    func object(_ path: String) async throws -> Data
    /// The object, and whether what came is the copy the reader's node kept from before. A source that is no server keeps none.
    func object(noting path: String) async throws -> (data: Data, keptCopy: Bool)
    /// The tool output of one conversation's steps, by `<turn id>:<step number>` (the page's `GET steps?conv=<id>`): fetched when a step's
    /// sheet needs it. `machine` is the linked machine the conversation lives on (the page's `&machine=<id>`), nil for this one. A conversation
    /// with no output kept gives an empty dictionary.
    func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String]
}

extension ReaderSource {
    /// A source with no outputs (a stand-in that keeps none).
    public func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { [:] }

    public func object(noting path: String) async throws -> (data: Data, keptCopy: Bool) { (try await object(path), false) }

    /// A listed conversation as turns: the one way the reader reads a conversation the list names, so another machine's is always marked
    /// as that machine's. `object` is the entry's newest object where it has one; the whole object otherwise.
    public func conversation(of entry: LiveIndex.Entry, object path: String? = nil) async throws -> LiveConversation {
        let read = try await object(noting: path ?? entry.object)
        var conversation = try LiveConversation.decode(read.data, machine: entry.machine)
        conversation.isKeptCopy = read.keptCopy
        return conversation
    }
}

enum StepOutputsFile {
    /// A conversation's id as the reader's route takes it (`api.js`: `[A-Za-z0-9_-]{1,64}`).
    static func validID(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil }

    /// `{ "outputs": { "<uid>:<n>": "text", ... } }` as the reader writes it; a value that is not text is left out.
    static func decode(_ data: Data) -> [String: String] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let outputs = o["outputs"] as? [String: Any] else { return [:] }
        return outputs.compactMapValues { $0 as? String }
    }
}

public enum ReaderSourceError: Error, Equatable {
    /// An object path the index gave that is not a plain relative `x/<name>.json` (a `..`, a scheme, a deeper folder).
    case badPath(String)
    case status(Int)
    /// The reader's lite page itself was refused or missing (the page that carries the token), apart from a refused object.
    case pageStatus(Int)
    /// The reader's page carried no usable token (no tag, an unfilled slot, a value of the wrong shape).
    case noToken
    /// The address is not a reader on this Mac: the token is never sent anywhere but loopback.
    case notLoopback
}

enum ObjectPath {
    /// Only `<one letter or word>/<name>.json` with plain characters: an index can never send a read elsewhere. One more shape is taken, the
    /// object of another machine's conversation, `m/<machine>/s/<name>.json`, or its answer sheet, `m/<machine>/a/<name>.json` (the reader's
    /// own rules, `PEER_OBJECT_RE` and `PEER_SHEET_RE` in api.js). Nothing else.
    static func valid(_ p: String) -> Bool {
        guard !p.contains("..") else { return false }
        if p.range(of: "^[a-z]{1,8}/[A-Za-z0-9._-]{1,128}\\.json\\z", options: .regularExpression) != nil { return true }
        return p.range(of: "^m/[a-z][a-z0-9-]{0,15}/[sa]/[A-Za-z0-9_-]{1,64}\\.json\\z", options: .regularExpression) != nil
    }

    /// A machine's id as the reader writes it: a lowercase letter, then up to 15 lowercase letters, digits or hyphens.
    static func validMachine(_ m: String) -> Bool { m.range(of: "^[a-z][a-z0-9-]{0,15}\\z", options: .regularExpression) != nil }

    /// The machine an object's path lies under (`m/<machine>/...`); nil for this machine's own.
    static func machine(of p: String) -> String? {
        let parts = p.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 2, parts[0] == "m", validMachine(String(parts[1])) else { return nil }
        return String(parts[1])
    }
}

/// Refuses every redirect. URLSession copies a request's headers onto the request a redirect names, so a redirect to another host would
/// take the token with it; the redirect's own answer (a 3xx) is returned instead and reads as a plain status error.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// The ephemeral session of a source (no disk cache, no stored cookies), ended when the last copy of the source goes.
final class ReaderTransport: @unchecked Sendable {
    let session: URLSession
    init() {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 15
        // Every column, the polls and the writer share these, and a read of a machine that fell silent holds one until it times out: the
        // limit leaves room for this Mac's own reads and sends. A browser gives the web page as many.
        c.httpMaximumConnectionsPerHost = 6
        // Straight to loopback, whatever proxy the system names: the token header must not go through one.
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { session.finishTasksAndInvalidate() }
}

/// The reader's server. `base` is the lite page's folder (`http://localhost:8768/setup/transcript-reader/out/live/`). The reader serves
/// the objects only to a request that carries its per-start token, which it writes into its own pages (decision on ROADMAP N111): the
/// source reads the token from the lite page beside `base`, keeps it in memory, sends it with every read, and when a read is refused (the
/// reader restarted and made a new one) fetches it again once and tries that read once more. GETs only, loopback only. The address, the
/// session and the token are a `ReaderConnection`, which the reader's writer shares (ROADMAP N132).
public struct HTTPReaderSource: ReaderSource {
    public let connection: ReaderConnection
    public var base: URL { connection.base }
    var transport: ReaderTransport { connection.transport }
    var keeper: TokenKeeper { connection.keeper }

    public init(base: URL) { connection = ReaderConnection(base: base) }
    public init(connection: ReaderConnection) { self.connection = connection }

    /// The lite page's folder on the server an address of the reader page (`.../out/prototype.html` or `.../out/live/index.html`) is on.
    public static func liveFolder(forReaderPage url: URL) -> URL? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.query = nil; c.fragment = nil
        let p = c.path
        if let r = p.range(of: "/out/", options: .backwards) { c.path = String(p[..<r.upperBound]) + "live/" } else { return nil }
        return c.url
    }

    /// Whether an address is the reader on this Mac: http or https, and a host that names loopback.
    static func isLoopback(_ url: URL) -> Bool { ReaderConnection.isLoopback(url) }

    static let tokenHeader = ReaderConnection.tokenHeader

    func fetchToken() async throws -> ReaderToken { try await connection.fetchToken() }

    func get(_ rel: String) async throws -> Data { try await connection.get(rel) }

    /// The list is asked for as a caller that reads `machine`, so it names other machines' answer sheets too, each under `m/<machine>/a/`.
    public func index() async throws -> LiveIndex {
        let data = try await connection.getNoting(try connection.absolute("index.json"), machines: true).data
        return try JSONDecoder().decode(LiveIndex.self, from: data)
    }

    public func object(_ path: String) async throws -> Data { try await object(noting: path).data }

    public func object(noting path: String) async throws -> (data: Data, keptCopy: Bool) {
        guard ObjectPath.valid(path) else { throw ReaderSourceError.badPath(path) }
        // Another machine's object is asked for as a caller that reads `machine`, so it lists its files, each with that machine in its id, and
        // its answer sheet. This Mac's own objects are asked for as before.
        return try await connection.getNoting(try connection.absolute(path), machines: ObjectPath.machine(of: path) != nil)
    }

    /// The reader's route for a conversation's step outputs (`GET /api/transcript-reader/steps?conv=<id>`, at the root of the server the lite
    /// page's folder is on): a GET with the same token as the objects.
    public func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] {
        guard StepOutputsFile.validID(id) else { throw ReaderSourceError.badPath(id) }
        if let machine, !ObjectPath.validMachine(machine) { throw ReaderSourceError.badPath(machine) }
        let data = try await get("/api/transcript-reader/steps?conv=\(id)" + (machine.map { "&machine=\($0)" } ?? ""))
        return await Task.detached(priority: .userInitiated) { StepOutputsFile.decode(data) }.value
    }
}

/// A folder with `index.json`, `s/` and `n/`, read from disk.
public struct FolderReaderSource: ReaderSource {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    public func index() async throws -> LiveIndex {
        let url = folder.appendingPathComponent("index.json")
        return try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(LiveIndex.self, from: Data(contentsOf: url)) }.value
    }

    public func object(_ path: String) async throws -> Data {
        guard ObjectPath.valid(path) else { throw ReaderSourceError.badPath(path) }
        let url = folder.appendingPathComponent(path)
        return try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url, options: .mappedIfSafe) }.value
    }

    /// `steps/<id>.json` in the folder, `m/<machine>/steps/<id>.json` for another machine's (the made-up data's layout): none when the file
    /// is not there.
    public func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] {
        guard StepOutputsFile.validID(id) else { throw ReaderSourceError.badPath(id) }
        if let machine, !ObjectPath.validMachine(machine) { throw ReaderSourceError.badPath(machine) }
        let url = folder.appendingPathComponent((machine.map { "m/\($0)/" } ?? "") + "steps/\(id).json")
        return await Task.detached(priority: .userInitiated) { (try? Data(contentsOf: url)).map(StepOutputsFile.decode) ?? [:] }.value
    }
}
