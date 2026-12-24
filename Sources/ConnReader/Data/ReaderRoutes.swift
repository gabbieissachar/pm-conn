// A GET of any route of the reader's server (`/api/transcript-reader/<name>?<query>`) with the page token, for the slices that read more than
// the lite page's files: the open asks, the pins, hidden and queue lists, the board's state (ROADMAP N132). Reads only; the POST side is
// `ReaderWriter`. The route is never trusted: the address is built from the connection's own scheme, host and port, so no string can send the
// token to another place.
import Foundation

public protocol ReaderRouteSource: ReaderSource {
    /// The body of a GET of `path` (`/api/transcript-reader/open-asks`, with a query when the route takes one), as bytes. A status other than 200 is
    /// `ReaderSourceError.status`; a path that is not a plain reader route is `badPath`, with no request made.
    func route(_ path: String) async throws -> Data
}

enum ReaderRoutePath {
    static let prefix = "/api/transcript-reader/"

    /// The header that says the caller reads the `machine` on what it is given, so the reader hands it another machine's marks and files.
    static let machinesHeader = "x-transcript-reader-machines"
    /// The lists that hold other machines' items for such a caller (`api.js` `mergedKept`). Their reads and their changes both send the header: a
    /// change of this Mac's own answered without it would list none of the others'.
    static let mergedLists: Set<String> = ["pins", "stars", "hidden"]

    /// Whether a GET of `path` is a read of one of those lists.
    static func readsMachines(_ path: String) -> Bool {
        path.hasPrefix(prefix) && mergedLists.contains(String(path.dropFirst(prefix.count).prefix { $0 != "?" }))
    }

    /// The address of a route under the server, or nil when the path is not a plain route of the reader: it must start with the reader's prefix,
    /// name its route with plain characters, hold no `..`, no empty segment, no scheme or host and no fragment, and carry a query made of plain
    /// characters only. The scheme, host and port are those of `base`, whatever the string says.
    static func url(_ path: String, on base: URL) -> URL? {
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(parts[0])
        let query = parts.count > 1 ? String(parts[1]) : nil
        guard name.hasPrefix(prefix), name.count <= 128,
              name.range(of: "^/api/transcript-reader/[A-Za-z0-9][A-Za-z0-9._~-]*(/[A-Za-z0-9][A-Za-z0-9._~-]*)*\\z", options: .regularExpression) != nil,
              !name.contains(".."), !name.contains("//") else { return nil }
        if let q = query {
            // Every `%` must start a valid escape: URLComponents traps on a query with a bare one.
            guard q.count <= 1024, q.range(of: "^([A-Za-z0-9._~=&,:+@/-]|%[0-9A-Fa-f]{2})*\\z", options: .regularExpression) != nil else { return nil }
        }
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        c.user = nil; c.password = nil
        c.path = name
        c.percentEncodedQuery = query
        c.fragment = nil
        return c.url
    }
}

extension HTTPReaderSource: ReaderRouteSource {
    public func route(_ path: String) async throws -> Data {
        guard let url = ReaderRoutePath.url(path, on: connection.base) else { throw ReaderSourceError.badPath(path) }
        return try await connection.getNoting(url, machines: ReaderRoutePath.readsMachines(path)).data
    }
}
