// A stand-in for the transcript reader's server, for the tests of how the native reader gets and sends the page token (ROADMAP N111).
// It listens on 127.0.0.1 on a port the system picks (never one of the owner's), serves a folder written by `FakeReaderData` under the
// reader's real path, and behaves like the reader's guard where that matters: the lite page carries a token (made at run time, as the
// real reader makes one at each start; `restart()` makes another), an object is served only to a request with that token and a loopback
// Host, and a page asked for by a script rather than a tab is refused. It also answers a POST by the guard's rules (`guard.js`: a Host that
// names loopback, a Fetch-Metadata of same-origin or none, an `Origin` equal to its own origin, a JSON content type, the token, a body within
// the route's cap) so a test of the native reader's writer proves what the real guard would, and a GET of any route a test put in `routes`.
// A `send` or `upload` that names a machine is answered by `FakeFarNode`, unless the test set an answer for that route.
// It records every request. It writes no file.
import Foundation
import Network

/// True for the first caller only: a continuation is resumed once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

final class FakeReaderServer: @unchecked Sendable {
    enum Page { case normal, noTag, unfilledSlot, shortValue, upperCase, notFound, refused }

    struct Seen: Equatable {
        var method: String
        var path: String
        var host: String
        var hasToken: Bool
        var tokenOK: Bool
        var fetchMetadata: Bool
        var status: Int
        /// The `Origin` header as sent (nil: none), and whether it names this server.
        var origin: String? = nil
        var originOK = false
        var contentType: String? = nil
        var bodyLength = 0
        /// The query string of the request, without the `?` (nil: none).
        var query: String? = nil
        /// The header that asks for linked machines' things too (nil: none).
        var machines: String? = nil
    }

    static let livePath = "/setup/transcript-reader/out/live/"

    let folder: URL
    private let queue = DispatchQueue(label: "fake-reader")
    private let lock = NSLock()
    private var listener: NWListener?
    private var _port: UInt16 = 0
    private var _token = FakeReaderServer.newToken()
    private var _seen: [Seen] = []
    private var _page = Page.normal
    private var _refuseObjects = false
    private var _rotate = false
    private var _indexRedirect: String?
    private var _pageRedirect: String?
    private var _routes: [String: Data] = [:]
    private var _postAnswers: [String: (Int, Data)] = [:]
    private var _postCaps: [String: Int] = [:]
    private var _bodies: [Data] = []
    private var _dropPosts = false
    private var _holdPosts = false
    private var _keptFar = false
    private var _holdFar = false
    private var _postDelay: Double = 0
    private var _held: [NWConnection] = []
    private var _far = FakeFarNode()

    init(folder: URL) { self.folder = folder }

    /// The origins the guard accepts for this port (`guard.js`: loopback host names, plain http).
    static func origins(port: UInt16) -> Set<String> { ["http://localhost:\(port)", "http://127.0.0.1:\(port)", "http://[::1]:\(port)"] }

    /// 64 lowercase hex characters from the system's random numbers: one per start of the fake, as the reader makes one per start.
    static func newToken() -> String { (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

    /// The list a caller without the machines header gets: no `sheets` entry of another machine's conversation.
    static func withoutFarSheets(_ data: Data) -> Data {
        guard var index = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let sheets = index["sheets"] as? [String: [String: Any]] else { return data }
        let own = sheets.filter { ($0.value["object"] as? String)?.hasPrefix("m/") != true }
        if own.count == sheets.count { return data }
        index["sheets"] = own
        return (try? JSONSerialization.data(withJSONObject: index)) ?? data
    }

    static func start(folder: URL) async throws -> FakeReaderServer {
        let s = FakeReaderServer(folder: folder)
        try await s.listen()
        return s
    }

    private func listen() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let once = Once()
            l.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { k.resume() }
                case .failed(let e): if once.first() { k.resume(throwing: e) }
                default: break
                }
            }
            l.start(queue: queue)
        }
        _port = l.port?.rawValue ?? 0
        listener = l
    }

    func stop() { listener?.cancel(); listener = nil; lock.withLock { _held.forEach { $0.cancel() }; _held = [] } }

    var port: UInt16 { _port }
    /// The lite page's folder as the native reader is given it.
    var base: URL { URL(string: "http://127.0.0.1:\(_port)\(Self.livePath)")! }

    // MARK: What the test changes and reads

    /// The token the reader holds now. Only the test sees it, in memory.
    var token: String { lock.withLock { _token } }
    func restart() { lock.withLock { _token = Self.newToken() } }
    var page: Page { get { lock.withLock { _page } } set { lock.withLock { _page = newValue } } }
    /// Every object read is refused, whatever it carries (the guard objects to something else, such as the Host).
    var refuseObjects: Bool { get { lock.withLock { _refuseObjects } } set { lock.withLock { _refuseObjects = newValue } } }
    /// Each fetch of the page makes a new token, which the page carries.
    var rotate: Bool { get { lock.withLock { _rotate } } set { lock.withLock { _rotate = newValue } } }
    var indexRedirect: String? { get { lock.withLock { _indexRedirect } } set { lock.withLock { _indexRedirect = newValue } } }
    var pageRedirect: String? { get { lock.withLock { _pageRedirect } } set { lock.withLock { _pageRedirect = newValue } } }

    /// GET routes of the reader's server a test serves: the path (`/api/transcript-reader/open-asks`) to the body, for a request with the token.
    var routes: [String: Data] { get { lock.withLock { _routes } } set { lock.withLock { _routes = newValue } } }
    /// What a POST to a route answers once the guard let it through: the status and body (default 200 `{"status":"ok"}`).
    func answerPost(_ route: String, status: Int, body: String) { lock.withLock { _postAnswers[route] = (status, Data(body.utf8)) } }
    /// A route's body cap in bytes (default 16 KB, the reader's own for a JSON route).
    func capPost(_ route: String, bytes: Int) { lock.withLock { _postCaps[route] = bytes } }
    /// A POST the guard let through is dropped: the connection closes with no answer, as when the reader dies mid-request.
    var dropPosts: Bool { get { lock.withLock { _dropPosts } } set { lock.withLock { _dropPosts = newValue } } }
    /// A POST the guard let through is never answered and its connection stays open, as when the reader hangs: the client's own timeout ends it.
    var holdPosts: Bool { get { lock.withLock { _holdPosts } } set { lock.withLock { _holdPosts = newValue } } }
    /// Another machine's object is answered with the copy the node kept from before, and says so (`X-Peer-Cached`), as `api.js` does.
    var keptFar: Bool { get { lock.withLock { _keptFar } } set { lock.withLock { _keptFar = newValue } } }
    /// A read of another machine's object is never answered and its connection stays open, as while the node waits on a machine that fell silent.
    var holdFar: Bool { get { lock.withLock { _holdFar } } set { lock.withLock { _holdFar = newValue } } }
    /// A POST's answer is sent this many seconds late, as the send route answers only after it typed the message and read the log.
    var postDelay: Double { get { lock.withLock { _postDelay } } set { lock.withLock { _postDelay = newValue } } }
    /// The body of every POST that reached a handler, in order (a test's own data, in memory).
    var postBodies: [Data] { lock.withLock { _bodies } }
    var posts: [Seen] { seen.filter { $0.method == "POST" } }
    /// What the next far sends meet, in order; with none left, they are delivered.
    func farFates(_ fates: [FakeFarNode.Fate]) { lock.withLock { _far.fates = fates } }
    /// What was typed into the far pane.
    var farTyped: [FakeFarNode.Typed] { lock.withLock { _far.typed } }
    /// The machine no longer has the photos it saved.
    func farLosesPhotos(_ machine: String) { lock.withLock { _far.losePhotos(machine) } }

    var seen: [Seen] { lock.withLock { _seen } }
    var pageFetches: Int { seen.filter { $0.path == Self.livePath + "index.html" }.count }
    var objectReads: [Seen] { seen.filter { $0.path != Self.livePath + "index.html" } }

    // MARK: Serving

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        var buffer = Data()
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
                if let data { buffer.append(data) }
                if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                    // A POST's body follows the head: wait for as many bytes as Content-Length says (at most 4 MB).
                    let want = min(4 * 1024 * 1024, head.components(separatedBy: "\r\n").compactMap { l -> Int? in
                        l.lowercased().hasPrefix("content-length:") ? Int(l.dropFirst(15).trimmingCharacters(in: .whitespaces)) : nil }.first ?? 0)
                    let have = buffer.count - end.upperBound
                    if have >= want { self?.respond(head, body: Data(buffer[end.upperBound...].prefix(want)), on: c) }
                    else if done || error != nil { c.cancel() } else { read() }
                } else if done || error != nil { c.cancel() } else { read() }
            }
        }
        read()
    }

    private func respond(_ head: String, body requestBody: Data, on c: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ").map(String.init)
        let method = parts.first ?? "", target = parts.count > 1 ? parts[1] : "/"
        var headers: [String: String] = [:]
        for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let host = headers["host"] ?? ""
        let hostOK = ["127.0.0.1:\(_port)", "localhost:\(_port)", "[::1]:\(_port)"].contains(host.lowercased())
        let sent = headers["x-transcript-reader-token"]
        let (status, extra, body): (Int, [String], Data) = lock.withLock {
            let tokenOK = sent == _token
            func text(_ s: Int, _ m: String) -> (Int, [String], Data) { (s, [], Data(m.utf8)) }
            func refusal(_ s: Int, _ m: String) -> (Int, [String], Data) {
                (s, ["Content-Type: application/json"], Data("{\"status\":\"error\",\"code\":\"refused\",\"message\":\"\(m)\"}".utf8))
            }
            if method == "OPTIONS" { return refusal(403, "Cross-origin preflight is not allowed for this endpoint") }
            if method == "POST" {
                // The guard's order (guard.js `evaluate`): Host, Fetch-Metadata, Origin, content type, token. Then the route's own body cap.
                guard hostOK else { return refusal(403, "Host not allowed for this endpoint") }
                if let site = headers["sec-fetch-site"], site != "same-origin", site != "none" { return refusal(403, "Cross-site request refused") }
                guard let origin = headers["origin"] else { return refusal(403, "Origin header required") }
                guard Self.origins(port: _port).contains(origin.lowercased()) else { return refusal(403, "Origin not allowed for this endpoint") }
                guard (headers["content-type"] ?? "").split(separator: ";").first.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) == "application/json" else {
                    return refusal(415, "JSON body required")
                }
                guard tokenOK else { return refusal(403, "Missing or invalid token") }
                guard path.hasPrefix("/api/transcript-reader/") else { return text(404, "Not found") }
                let route = String(path.dropFirst("/api/transcript-reader/".count))
                if requestBody.count > (_postCaps[route] ?? 16 * 1024) {
                    return (413, ["Content-Type: application/json"], Data("{\"status\":\"error\",\"code\":\"error\",\"message\":\"Message too long.\"}".utf8))
                }
                _bodies.append(requestBody)
                if _dropPosts { return (-1, [], Data()) }
                if _holdPosts { return (-2, [], Data()) }
                if route == "send" || route == "upload", _postAnswers[route] == nil,
                   let json = (try? JSONSerialization.jsonObject(with: requestBody)) as? [String: Any], json["machine"] != nil {
                    let far = route == "send" ? _far.answer(json) : _far.upload(json)
                    guard let st = far.status else { return (-1, [], Data()) }
                    return (st, ["Content-Type: application/json"], (try? JSONSerialization.data(withJSONObject: far.body)) ?? Data())
                }
                let (st, b) = _postAnswers[route] ?? (200, Data("{\"status\":\"ok\"}".utf8))
                return (st, ["Content-Type: application/json"], b)
            }
            guard method == "GET" else { return text(405, "GET only") }
            guard hostOK else { return text(403, "Host not allowed") }
            // The guard checks these on a GET too when they are sent (a client with none is let through).
            if let origin = headers["origin"], !Self.origins(port: _port).contains(origin.lowercased()) { return refusal(403, "Origin not allowed for this endpoint") }
            if let site = headers["sec-fetch-site"], site != "same-origin", site != "none" { return refusal(403, "Cross-site request refused") }
            if path == Self.livePath + "index.html" {
                // Like the reader's page route: a page is for a browser tab, never a script's fetch (a client with no Fetch-Metadata is let through).
                if let mode = headers["sec-fetch-mode"], mode != "navigate" { return text(403, "Open this page in its own browser tab.") }
                if let to = _pageRedirect { return (302, ["Location: \(to)"], Data()) }
                if _rotate { _token = Self.newToken() }
                var tag: String
                switch _page {
                case .notFound: return text(404, "Not built yet")
                case .refused: return text(403, "Host not allowed for this endpoint")
                case .normal: tag = "<meta name=\"reader-token\" content=\"\(_token)\">"
                case .noTag: tag = "<meta name=\"viewport\" content=\"width=device-width\">"
                case .unfilledSlot: tag = "<meta name=\"reader-token\" content=\"__READER_TOKEN__\">"
                case .shortValue: tag = "<meta name=\"reader-token\" content=\"\(_token.prefix(40))\">"
                case .upperCase: tag = "<meta name=\"reader-token\" content=\"\(_token.uppercased())\">"
                }
                // A page far larger than its head, as the real one is (about 1.1 MB): a client that reads the head and stops is fine.
                let page = "<!doctype html><html><head><meta charset=\"utf-8\">\(tag)<title>fake lite page</title></head><body>" + String(repeating: "x", count: 300_000) + "</body></html>"
                return (200, ["Content-Type: text/html; charset=utf-8"], Data(page.utf8))
            }
            if let served = _routes[path] {
                guard tokenOK, !_refuseObjects else { return text(403, "Missing or invalid token") }
                return (200, ["Content-Type: application/json; charset=utf-8"], served)
            }
            // The reader's route for a conversation's step outputs: token-guarded like the objects, served from the folder's `steps/`.
            if path == "/api/transcript-reader/steps" {
                guard tokenOK, !_refuseObjects else { return text(403, "Missing or invalid token") }
                let conv = target.split(separator: "?", maxSplits: 1).dropFirst().first.flatMap { q in q.split(separator: "&").first { $0.hasPrefix("conv=") }.map { String($0.dropFirst(5)) } } ?? ""
                guard conv.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return text(400, "Invalid conversation.") }
                let file = (try? Data(contentsOf: folder.appendingPathComponent("steps/\(conv).json"))) ?? Data("{\"status\":\"ok\",\"outputs\":{}}".utf8)
                return (200, ["Content-Type: application/json; charset=utf-8"], file)
            }
            guard path.hasPrefix(Self.livePath) else { return text(404, "Not found") }
            let rel = String(path.dropFirst(Self.livePath.count))
            if rel == "index.json", let to = _indexRedirect { return (302, ["Location: \(to)"], Data()) }
            guard tokenOK, !_refuseObjects else { return text(403, "Missing or invalid token") }
            guard rel.range(of: "^(index|[sna]/[A-Za-z0-9_-]{1,64}|m/[a-z][a-z0-9-]{0,15}/[sa]/[A-Za-z0-9_-]{1,64})\\.json$", options: .regularExpression) != nil,
                  var data = try? Data(contentsOf: folder.appendingPathComponent(rel)) else { return text(404, "Not found") }
            let far = rel.hasPrefix("m/")
            // Like the reader: another machine's answer sheets are listed and served only to a caller that says it reads `machine`.
            if headers["x-transcript-reader-machines"] != "1" {
                if far && rel.split(separator: "/").dropFirst(2).first == "a" { return text(404, "Not found") }
                if rel == "index.json" { data = Self.withoutFarSheets(data) }
            }
            if far && _holdFar { return (-2, [], Data()) }
            return (200, ["Content-Type: application/json; charset=utf-8"] + (far && _keptFar ? ["X-Peer-Cached: 1797000000000"] : []), data)
        }
        lock.withLock {
            _seen.append(Seen(method: method, path: path, host: host, hasToken: sent != nil, tokenOK: sent != nil && sent == _token,
                              fetchMetadata: headers.keys.contains { $0.hasPrefix("sec-fetch-") }, status: max(status, 0),
                              origin: headers["origin"], originOK: headers["origin"].map { Self.origins(port: _port).contains($0.lowercased()) } ?? false,
                              contentType: headers["content-type"], bodyLength: requestBody.count,
                              query: target.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init),
                              machines: headers["x-transcript-reader-machines"]))
        }
        if status == -2 { lock.withLock { _held.append(c) }; return }
        if status < 0 { c.cancel(); return }
        let reason = [200: "OK", 302: "Found", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large", 415: "Unsupported Media Type", 500: "Internal Server Error", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout"][status] ?? "Status"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\(extra.map { $0 + "\r\n" }.joined())\r\n".utf8)
        out.append(body)
        let answer = { c.send(content: out, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() }) }
        let delay = method == "POST" ? postDelay : 0
        if delay > 0 { queue.asyncAfter(deadline: .now() + delay, execute: answer) } else { answer() }
    }
}
