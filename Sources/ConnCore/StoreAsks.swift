// Open asks read from the reader store's own feed (S2b), and the read state that the store shares with the phone.
//
// The store's ingest daemon (setup/transcript-reader/store/, `open-asks.json` beside the database) derives each conversation's open asks from the stored
// turns by the builder's own rules and writes the live panes' asks in the shape `OpenAsksFeed` already reads, plus four fields of its own:
//   { "source": "store", "heartbeat_at": <epoch seconds of the ingest's last heartbeat>, "generated_at": "<ISO time>",
//     "marks": [ { "key": "<herdr>\u{1F}<pane>\u{1F}<turn>", "state": "read" | "unread", "at": <epoch seconds>, "device": "mac" | "phone" } ] , ... }
// A file needs no token and no reader page, so Conn that reads it holds no 86 MB page to ask. The feed is rewritten at least every 5 seconds while the daemon lives
// and its `heartbeat_at` follows the ingest's heartbeat, so a feed older than `StoreAsksFeed.maxAge` is a daemon that stopped: Conn then asks the reader's old route.
//
// Marks: a click on an ask (or "Mark as Read") is a mark. Conn applies it at once and drops one small JSON file into the store's `marks-spool/` folder; the daemon
// applies it within about half a second and the feed carries it back, so the phone reads the same state. The later time wins, whichever device made it.
//
// Everything here is pure (apart from the one file write) so the freshness rule, the merge and the spool file are tested without a window or a daemon.
import Foundation

/// One mark the store holds: an ask read or unread, by `OpenAsk.readKey`.
public struct AskMark: Equatable, Sendable {
    public var key: String
    public var isRead: Bool
    public var at: Date
    public var device: String

    public init(key: String, isRead: Bool, at: Date, device: String = "mac") { self.key = key; self.isRead = isRead; self.at = at; self.device = device }
}

/// What the store's feed said: the asks (the reader's shape), when the ingest last beat, and the newest marks.
public struct StoreAsksFeed: Equatable, Sendable {
    public var feed: OpenAsksFeed
    public var heartbeatAt: Date?
    public var marks: [AskMark]

    /// A feed whose clock or whose ingest heartbeat is older than this is the work of a daemon that is no longer running (the daemon rewrites it every 5 seconds).
    public static let maxAge: TimeInterval = 30

    public init(feed: OpenAsksFeed, heartbeatAt: Date? = nil, marks: [AskMark] = []) { self.feed = feed; self.heartbeatAt = heartbeatAt; self.marks = marks }

    /// The feed in these bytes, or nil when they are not the store's (not a feed, or one that does not say `"source": "store"`: the reader's own route answers without it).
    public static func parse(_ data: Data) -> StoreAsksFeed? {
        guard let feed = OpenAsksFeed.parse(data), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (root["source"] as? String) == "store" else { return nil }
        var marks: [String: AskMark] = [:]
        for case let item as [String: Any] in (root["marks"] as? [Any]) ?? [] {
            guard let key = item["key"] as? String, !key.isEmpty, let state = item["state"] as? String, state == "read" || state == "unread",
                  let at = OpenAsksFeed.time(item["at"]) else { continue }
            let mark = AskMark(key: key, isRead: state == "read", at: at, device: (item["device"] as? String) ?? "")
            if let have = marks[key], have.at >= at { continue }
            marks[key] = mark
        }
        return StoreAsksFeed(feed: feed, heartbeatAt: OpenAsksFeed.time(root["heartbeat_at"]), marks: marks.values.sorted { $0.at > $1.at })
    }

    /// Whether this feed is the answer of a daemon that is running now: both its own clock and the ingest's heartbeat are recent. A feed with neither is stale.
    public func isFresh(now: Date) -> Bool {
        guard let beat = heartbeatAt, let made = feed.generatedAt else { return false }
        return now.timeIntervalSince(beat) <= Self.maxAge && now.timeIntervalSince(made) <= Self.maxAge
    }
}

extension OpenAsksSource {
    /// The store's feed file: `<store folder>/open-asks.json`. The folder is `CONN_READER_STORE_DIR` when it is set (a lab, a test), else the reader store's default.
    public static func storeFeedURL(environment: [String: String] = ProcessInfo.processInfo.environment, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        storeFolder(environment: environment, home: home).appendingPathComponent("open-asks.json")
    }

    /// Where a mark is dropped for the daemon.
    public static func storeSpoolURL(environment: [String: String] = ProcessInfo.processInfo.environment, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        storeFolder(environment: environment, home: home).appendingPathComponent("marks-spool", isDirectory: true)
    }

    static func storeFolder(environment: [String: String], home: URL) -> URL {
        if let named = environment["CONN_READER_STORE_DIR"], !named.isEmpty {
            return URL(fileURLWithPath: (named as NSString).expandingTildeInPath, isDirectory: true)
        }
        return home.appendingPathComponent(".config/conn-transcript-reader/store", isDirectory: true)
    }

    /// One read of the store's feed file: nil when the file is missing, cannot be read, or is not the store's feed. Never throws, never waits.
    public static func fetchStore(_ url: URL) -> StoreAsksFeed? {
        (try? Data(contentsOf: url)).flatMap(StoreAsksFeed.parse)
    }
}

/// Marks Conn made that the store's feed has not carried back yet. The feed is a moment behind a click (the daemon applies the spool within about half a second and
/// rewrites the feed on its next tick), so until it says the same or newer, the click stands over what the feed says of that ask.
public struct AskMarkLedger: Equatable, Sendable {
    public private(set) var pending: [String: AskMark] = [:]
    /// A mark the feed has not shown after this long is given up on (the daemon is down: the spool keeps it; the feed will say it when the daemon is back).
    public static let patience: TimeInterval = 120

    public init() {}

    public mutating func record(_ mark: AskMark) { pending[mark.key] = mark }

    /// Forget the marks the store's marks have caught up with, and the ones too old to wait for.
    public mutating func settle(with stored: [AskMark], now: Date) {
        let byKey = Dictionary(stored.map { ($0.key, $0) }, uniquingKeysWith: { a, b in a.at >= b.at ? a : b })
        pending = pending.filter { key, mark in
            if let seen = byKey[key], seen.at >= mark.at { return false }
            return now.timeIntervalSince(mark.at) < Self.patience
        }
    }
}

extension AskReadState {
    /// The read state the store's marks say, with Conn's own marks that the store has not shown yet laid over them. A key the store says nothing about keeps what Conn had:
    /// an ask read before the store carried marks stays read. An unread mark removes the key; a read mark sets it with the time it was made.
    public func merged(with stored: [AskMark], pending: [String: AskMark] = [:], now: Date) -> AskReadState {
        var marked = self.marked
        for mark in stored.sorted(by: { $0.at < $1.at }) {
            if let mine = pending[mark.key], mine.at > mark.at { continue }
            if mark.isRead { marked[mark.key] = mark.at.timeIntervalSince1970 } else { marked[mark.key] = nil }
        }
        for mark in pending.values where !stored.contains(where: { $0.key == mark.key && $0.at >= mark.at }) {
            if mark.isRead { marked[mark.key] = mark.at.timeIntervalSince1970 } else { marked[mark.key] = nil }
        }
        var merged = AskReadState(marked: marked)
        merged.prune(now: now)
        return merged
    }

    /// The reads Conn has that the store does not know (an ask read before Conn took its read state from the store): written to the spool once, so the phone sees them too.
    public func marksMissing(from stored: [AskMark], limit: Int = 400) -> [AskMark] {
        let known = Set(stored.map(\.key))
        return marked.filter { !known.contains($0.key) }.sorted { $0.value > $1.value }.prefix(limit).map { AskMark(key: $0.key, isRead: true, at: Date(timeIntervalSince1970: $0.value)) }
    }
}

/// The spool the store's daemon drains (store/rstore/marks.py): one small JSON file for each mark, written under a temporary name and renamed, so a half-written file
/// is never read. The daemon owns the database; a client never opens it.
public enum StoreMarkSpool {
    public enum SpoolError: Error { case key, folder, write }

    /// The file for `mark`, in `folder` (made, owner-only, when it is not there). Returns the file's address.
    @discardableResult
    public static func write(_ mark: AskMark, to folder: URL, fileManager: FileManager = .default) throws -> URL {
        guard !mark.key.isEmpty, mark.key.utf8.count <= 512, !mark.key.contains("\u{0}") else { throw SpoolError.key }
        do { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { throw SpoolError.folder }
        let seconds = mark.at.timeIntervalSince1970
        let name = "\(Int(seconds * 1000))-\(UUID().uuidString.prefix(8).lowercased()).json"
        let body: [String: Any] = ["v": 1, "kind": "ask_read", "key": mark.key, "state": mark.isRead ? "read" : "unread", "at": seconds, "device": mark.device]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { throw SpoolError.write }
        let partial = folder.appendingPathComponent(".\(name).partial")
        let final = folder.appendingPathComponent(name)
        guard fileManager.createFile(atPath: partial.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw SpoolError.write }
        do { try fileManager.moveItem(at: partial, to: final) } catch { try? fileManager.removeItem(at: partial); throw SpoolError.write }
        return final
    }
}
