// The open asks of other machines (multi-machine slice H5; README "Machines" and "Open asks").
//
// The reader node keeps the asks of the machines it links to apart from this Mac's own (slice S3, `peerasks.js`) and writes them to `peer-asks.json` beside its other output, owner-only, rewritten
// when they change and at least every 10 seconds while a machine is up:
//   { "source": "peers", "generated_at": "<ISO time>", "heartbeat_at": <epoch seconds>, "machines": [...],
//     "asks": [ { "machine": "<machine id>", "pane_id": "w1:p3", "herdr": "<that machine's Herdr session>" | null, "session": "<reader session id>", "message": "<reply id>" | null,
//                 "lines": [...], "at": "<ISO time>", "tags": [...], "older": false, "key": "<machine>\u{1F}<herdr>\u{1F}<pane>\u{1F}<turn>" } ],
//     "marks": [ ... ] }
// An entry has the shape of the reader's own `open-asks` entry plus its machine, so `OpenAsksFeed.entry` reads both. Conn joins an ask to a row by (machine, Herdr session, pane) (`OpenAsks.init(peer:sessions:)`).
//
// The file is written by another machine's node and relayed: it is untrusted input. It is read once at most `maxBytes`, an entry that breaks a rule is skipped, every list is capped, and an entry that
// names this Mac's own machine id is dropped (a far ask must never take the read key of a local one). The marks in the file are another node's state; Conn does not read them (a mark on a far ask
// is kept in Conn only until the node's routes are in use), and it never writes the file.
import Foundation

public struct PeerAsksFeed: Equatable, Sendable {
    public var feed: OpenAsksFeed
    public var heartbeatAt: Date?

    /// A file that is bigger than this is not read.
    public static let maxBytes = 1_048_576
    public static let maxAsks = 200
    public static let maxLines = 6
    public static let maxLineLength = 500
    public static let maxTags = 8
    public static let maxTagLength = 80
    public static let maxFieldLength = 100
    /// The node rewrites the file every 10 seconds while a machine is up, so one older than three beats is a node that stopped.
    public static let maxAge: TimeInterval = 30
    /// A clock may run a little ahead of this Mac's; more than this is not a clock, it is a wrong or made-up time.
    public static let maxSkew: TimeInterval = 5
    /// No time in the file is later than the year 2100 or before 1970 (a hostile file's `1e30`, or epoch milliseconds, is no time at all).
    static let latest: TimeInterval = 4_102_444_800

    public init(feed: OpenAsksFeed, heartbeatAt: Date? = nil) { self.feed = feed; self.heartbeatAt = heartbeatAt }

    /// The feed in these bytes, or nil when they are not the peer feed (too big, not JSON, no `asks` list, or `source` is not `peers`). `local` is this Mac's id: its asks are left out.
    public static func parse(_ data: Data, local: MachineID = .local) -> PeerAsksFeed? {
        guard data.count <= maxBytes, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (root["source"] as? String) == "peers",
              let list = root["asks"] as? [Any] else { return nil }
        let generated = bounded(OpenAsksFeed.time(root["generated_at"]))
        var byKey: [String: OpenAsk] = [:]
        var order: [String] = []
        for item in list.prefix(maxAsks) {
            guard let o = item as? [String: Any], let rawMachine = o["machine"] as? String, let machine = MachineID(rawMachine), machine != local,
                  var ask = OpenAsksFeed.entry(o, machine: machine) else { continue }
            guard ask.paneID.utf8.count <= maxFieldLength, (ask.herdr?.utf8.count ?? 0) <= maxFieldLength else { continue }
            // A name with a control character (a trailing newline passes a `$` pattern) is not one the node writes.
            guard [rawMachine, ask.paneID, ask.session, ask.herdr ?? "", ask.message ?? ""].allSatisfy({ !hasControl($0) }) else { continue }
            ask.lines = ask.lines.prefix(maxLines).map { cap($0, maxLineLength) }
            ask.tags = ask.tags.prefix(maxTags).map { cap($0, maxTagLength) }
            // An ask is never newer than the file that carries it, so it cannot sort first for ever or stay out of the 24 hour fold.
            if let at = ask.at.flatMap(bounded) { ask.at = generated.map { min(at, $0.addingTimeInterval(maxSkew)) } ?? at } else { ask.at = nil }
            let key = machine.rawValue + "\u{1F}" + (ask.herdr ?? "") + "\u{1F}" + ask.paneID
            if let have = byKey[key] {
                if (ask.at ?? .distantPast) > (have.at ?? .distantPast) { byKey[key] = ask }
            } else { byKey[key] = ask; order.append(key) }
        }
        let feed = OpenAsksFeed(generatedAt: generated, asks: order.compactMap { byKey[$0] })
        return PeerAsksFeed(feed: feed, heartbeatAt: bounded(OpenAsksFeed.time(root["heartbeat_at"])))
    }

    private static func bounded(_ d: Date?) -> Date? { d.flatMap { (0...latest).contains($0.timeIntervalSince1970) ? $0 : nil } }
    private static func hasControl(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f } }
    /// At most `n` Unicode scalars: a character can be one scalar or thousands (combining marks), and the cap is on what is drawn.
    static func cap(_ s: String, _ n: Int) -> String { String(String.UnicodeScalarView(s.unicodeScalars.prefix(n))) }

    /// What the store takes from one read of the file: its asks when the node that wrote it is running (or the launch is a fixture, whose file describes one moment), else none.
    public static func answer(found: PeerAsksFeed?, now: Date, rebase: Bool) -> OpenAsksFeed? {
        guard let f = found else { return nil }
        return rebase || f.isFresh(now: now) ? f.feed : nil
    }

    /// Whether the node that wrote this is running now: its own clock and its heartbeat are both recent. A feed with neither is stale.
    public func isFresh(now: Date) -> Bool {
        guard let beat = heartbeatAt, let made = feed.generatedAt else { return false }
        func recent(_ t: Date) -> Bool { let age = now.timeIntervalSince(t); return age >= -Self.maxSkew && age <= Self.maxAge }
        return recent(beat) && recent(made)
    }
}

extension OpenAsksSource {
    /// The peer feed's file: `CONN_PEER_ASKS_FILE` when it is set (a test, a fixture), else `peer-asks.json` in the folder of the reader's glance feed (the reader's output folder).
    public static func peerFeedURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let named = environment["CONN_PEER_ASKS_FILE"], !named.isEmpty { return URL(fileURLWithPath: (named as NSString).expandingTildeInPath) }
        return ReaderChains.defaultFile(env: environment).deletingLastPathComponent().appendingPathComponent("peer-asks.json")
    }

    /// One read of the peer feed's file: nil when it is missing, too big, cannot be read, or is not the peer feed. Never throws, never waits.
    public static func fetchPeer(_ url: URL, local: MachineID = .local) -> PeerAsksFeed? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: PeerAsksFeed.maxBytes + 1) else { return nil }
        return PeerAsksFeed.parse(data, local: local)
    }
}
