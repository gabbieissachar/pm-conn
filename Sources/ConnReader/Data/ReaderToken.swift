// How the native reader gets the reader's per-start token (ROADMAP N111, option a). The reader makes a new token each time it starts and
// writes it into the pages it serves (`<meta name="reader-token">`, `setup/transcript-reader/api.js`); its own page script reads it from
// there and sends it on every fetch (`prototype/live.js`). The native reader does the same: it asks for the lite page, reads the tag, keeps
// the token in memory only and sends it, to the loopback reader only. Nothing here writes the token anywhere, and the token type cannot
// print itself, so a log line or an error text cannot carry it by accident. Foundation only: macOS and iOS.
import Foundation

/// The reader's token. Its text is reachable through one internal call (the request header) and prints as fixed words everywhere else:
/// `print`, string interpolation, `dump`, a debugger and an error that holds it all show "hidden".
public struct ReaderToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let text: String

    /// The reader's own rule (`live.js`): 64 lowercase hexadecimal characters, nothing else.
    public init?(_ candidate: String) {
        guard candidate.utf8.count == 64, candidate.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else { return nil }
        text = candidate
    }

    /// The value for the request header. The only place the text leaves the type.
    func reveal() -> String { text }

    public var description: String { "ReaderToken(hidden)" }
    public var debugDescription: String { "ReaderToken(hidden)" }
    public var customMirror: Swift.Mirror { Swift.Mirror(self, children: [], displayStyle: .struct) }
}

/// What the native reader reads from the reader's lite page.
enum ReaderPage {
    /// The tag sits near the top of the page (byte 1,019 of about 1.1 MB when the page was looked at): the head is all that is read.
    static let headLimit = 64 * 1024

    /// The token in the first bytes of the lite page, or nil: no tag, the tag's slot not filled (`__READER_TOKEN__`), or a value that is not
    /// 64 lowercase hex characters.
    static func token(inHead data: Data) -> ReaderToken? {
        let head = String(decoding: data.prefix(headLimit), as: UTF8.self)
        guard let tag = try? NSRegularExpression(pattern: #"<meta\s+name="reader-token"\s+content="([^"]*)"\s*/?>"#),
              let m = tag.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)), m.numberOfRanges == 2,
              let r = Range(m.range(at: 1), in: head) else { return nil }
        return ReaderToken(String(head[r]))
    }
}

/// Holds the token in memory and makes a new one when the reader refused the old. The source is shared by the open conversation and the
/// cache warmer, and after a reader restart several reads can be refused together: one fetch of the page serves them all.
actor TokenKeeper {
    typealias Fetch = @Sendable () async throws -> ReaderToken

    /// How long a renewal that gave back the same token is believed: a reader that refuses for a reason the token does not cure costs one
    /// fetch of its page in this time, not one for each refused read.
    nonisolated(unsafe) static var sameTokenWindow: TimeInterval = 5

    private var token: ReaderToken?
    private var inflight: Task<ReaderToken, Error>?
    private var unchanged: (token: ReaderToken, at: Date)?

    /// The token the next read sends: the one kept, or one fetched now.
    func current(fetch: @escaping Fetch) async throws -> ReaderToken {
        if let token { return token }
        return try await load(fetch)
    }

    /// A read sent with `used` was refused. When another read already stored a newer token, that one is the answer; otherwise the page is
    /// fetched again, once, however many reads ask at the same time.
    func renew(after used: ReaderToken, fetch: @escaping Fetch) async throws -> ReaderToken {
        if let token, token != used { return token }
        if let u = unchanged, u.token == used, Date().timeIntervalSince(u.at) < Self.sameTokenWindow { return used }
        let fresh = try await load(fetch)
        if fresh == used { unchanged = (used, Date()) }
        return fresh
    }

    private func load(_ fetch: @escaping Fetch) async throws -> ReaderToken {
        if let inflight { return try await inflight.value }
        let task = Task { try await fetch() }
        inflight = task
        defer { inflight = nil }
        let fresh = try await task.value
        token = fresh
        return fresh
    }
}
