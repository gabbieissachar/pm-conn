// The one connection to the reader's server that the native reader's reads and writes share: the address, the session, and the page token with
// its one renewal. `HTTPReaderSource` (reads of the lite page's files), `ReaderRouteSource` (reads of any route) and `HTTPReaderWriter` (POSTs)
// are built on it, so one fetch of the lite page serves all three and the rules for how a native client proves itself live in one place
// (ROADMAP N111, N132; the day the reader gets a route made for Conn, ROADMAP N114, this is what changes). Loopback only, no redirects, no
// proxy; the token is held in memory and never printed. Foundation only: macOS and iOS.
import Foundation

public final class ReaderConnection: Sendable {
    /// The lite page's folder (`http://localhost:8768/setup/transcript-reader/out/live/`), always ending in a slash.
    public let base: URL
    let transport = ReaderTransport()
    let keeper = TokenKeeper()
    static let tokenHeader = "x-transcript-reader-token"

    public init(base: URL) {
        self.base = base.absoluteString.hasSuffix("/") ? base : base.appendingPathComponent("")
    }

    /// Whether an address is the reader on this Mac: http or https, and a host that names loopback.
    static func isLoopback(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    var isLoopback: Bool { Self.isLoopback(base) }

    /// The origin of the server as the reader's guard writes it (`scheme://host:port`, host lower-cased, an IPv6 host in brackets): what a
    /// POST's `Origin` header must equal. Nil when the address has no scheme or host.
    var origin: String? {
        guard let scheme = base.scheme?.lowercased(), var host = base.host?.lowercased() else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        return "\(scheme)://\(host)" + (base.port.map { ":\($0)" } ?? "")
    }

    /// A path or address the way the lite page's folder resolves it (`index.json`, or `/api/...` at the server's root).
    func absolute(_ rel: String) throws -> URL {
        guard let url = URL(string: rel, relativeTo: base)?.absoluteURL else { throw ReaderSourceError.badPath(rel) }
        return url
    }

    /// Reads the token from the lite page: a plain GET of `index.html` beside `base`, only its first bytes.
    func fetchToken() async throws -> ReaderToken {
        guard isLoopback else { throw ReaderSourceError.notLoopback }
        var req = URLRequest(url: try absolute("index.html"))
        req.httpMethod = "GET"
        let (bytes, resp) = try await transport.session.bytes(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw ReaderSourceError.pageStatus(h.statusCode) }
        var head = Data()
        for try await b in bytes {
            head.append(b)
            // The tag is near the top: look for it every few KB and stop reading as soon as it is there.
            if head.count % 4096 == 0, let t = ReaderPage.token(inHead: head) { return t }
            if head.count >= ReaderPage.headLimit { break }
        }
        guard let t = ReaderPage.token(inHead: head) else { throw ReaderSourceError.noToken }
        return t
    }

    /// A failure of the request itself (not of fetching the token): it holds what URLSession threw, so a caller can tell a request that never
    /// reached the reader from one that may have run.
    struct RequestFailure: Error { let underlying: Error }

    /// Sends the request `make` builds for a token and returns the answer with its status, whatever it is. When the answer is a 403 (the guard
    /// refused: the reader may have restarted and made a new token) the page is read again once and the request is sent once more, but only
    /// when the token turned out to be a different one: the guard refuses before any handler runs, so nothing ran the first time, and a 403
    /// with the same token says nothing new. Any other answer, and any failure after the request left, is returned or thrown as it is and is
    /// never sent again. A failure of the request is thrown as `RequestFailure`; a failure to get the token is thrown as it is.
    /// `limit` stops reading an answer after that many bytes (nil: all of it). `isGuardRefusal` says whether the body of a 403 is the guard's
    /// refusal (the default: every 403 is); a POST passes a stricter test so a handler's own 403 is never sent again.
    func exchange(limit: Int? = nil, isGuardRefusal: (Data) -> Bool = { _ in true },
                  _ make: (ReaderToken) throws -> URLRequest) async throws -> (data: Data, status: Int) {
        let answer = try await exchangeNoting(limit: limit, isGuardRefusal: isGuardRefusal, make)
        return (answer.data, answer.status)
    }

    /// An answer, and whether it is the copy the reader's node kept from before, given because it could not ask the machine (`X-Peer-Cached`).
    typealias Answer = (data: Data, status: Int, keptCopy: Bool)

    private func exchangeNoting(limit: Int? = nil, isGuardRefusal: (Data) -> Bool = { _ in true },
                                _ make: (ReaderToken) throws -> URLRequest) async throws -> Answer {
        guard isLoopback else { throw ReaderSourceError.notLoopback }
        let fetch: TokenKeeper.Fetch = { try await self.fetchToken() }
        let token = try await keeper.current(fetch: fetch)
        let first = try await perform(try make(token), limit: limit)
        guard first.status == 403, isGuardRefusal(first.data) else { return first }
        let fresh = try await keeper.renew(after: token, fetch: fetch)
        guard fresh != token else { return first }
        return try await perform(try make(fresh), limit: limit)
    }

    private func perform(_ req: URLRequest, limit: Int?) async throws -> Answer {
        func answer(_ data: Data, _ resp: URLResponse) -> Answer {
            let http = resp as? HTTPURLResponse
            return (data, http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "X-Peer-Cached") != nil)
        }
        do {
            guard let limit else {
                let (data, resp) = try await transport.session.data(for: req)
                return answer(data, resp)
            }
            let (bytes, resp) = try await transport.session.bytes(for: req)
            var data = Data()
            for try await b in bytes {
                data.append(b)
                if data.count >= limit { break }
            }
            return answer(data, resp)
        } catch { throw RequestFailure(underlying: error) }
    }

    /// A request with the token header set, for a GET or a POST. `machines` adds the header that asks for other machines' things with theirs
    /// named (`ReaderRoutePath.machinesHeader`).
    static func authorised(_ url: URL, method: String, token: ReaderToken, machines: Bool = false) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(token.reveal(), forHTTPHeaderField: tokenHeader)
        if machines { req.setValue("1", forHTTPHeaderField: ReaderRoutePath.machinesHeader) }
        return req
    }

    /// A GET of an address under the server with the token and the one renewal. A status other than 200 is `ReaderSourceError.status`.
    func get(_ url: URL) async throws -> Data { try await getNoting(url).data }

    /// A GET as `get`, which also says whether the answer is a copy kept from before.
    func getNoting(_ url: URL, machines: Bool = false) async throws -> (data: Data, keptCopy: Bool) {
        let r: Answer
        do { r = try await exchangeNoting { Self.authorised(url, method: "GET", token: $0, machines: machines) } }
        catch let f as RequestFailure { throw f.underlying }
        if r.status != 200 { throw ReaderSourceError.status(r.status) }
        return (r.data, r.keptCopy)
    }

    func get(_ rel: String) async throws -> Data { try await get(try absolute(rel)) }
}
