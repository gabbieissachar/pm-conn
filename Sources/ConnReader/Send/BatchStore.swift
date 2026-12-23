// The comments waiting to go together, one list per conversation, kept like the drafts (a port of the page's `tr-batch` entries): across a switch to
// another conversation, a reload and a restart; an entry not written for 7 days is dropped, at most 50 are kept (the oldest go first), and a batch
// over 60,000 characters stays in memory only. Where the storage refuses, the entry is held in memory until the app closes. Foundation only.
import Foundation

/// One comment of a batch, as the page keeps it: the words, the pointer as written, the pointer without its part, and what the chip said.
public struct BatchItem: Codable, Equatable, Sendable {
    public var title: String
    public var passage: String
    public var typed: String
    public var pointer: String
    public var bare: String
    public init(title: String = "Message", passage: String = "", typed: String, pointer: String = "", bare: String = "") {
        self.title = title; self.passage = passage; self.typed = typed; self.pointer = pointer; self.bare = bare
    }
    public var part: BatchPart { BatchPart(pointer: pointer, bare: bare, typed: typed) }
}

struct BatchEntry: Codable, Equatable {
    var items: [BatchItem]
    var at: Double
}

public final class BatchStore {
    public static let prefix = "conn.reader.batch:"
    public static let days = 7.0
    public static let maxEntries = 50
    public static let maxText = 60_000

    private let storage: DraftStorage
    private let now: () -> Double
    private var held: [String: BatchEntry] = [:]

    public init(storage: DraftStorage, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) { self.storage = storage; self.now = now }

    private func alive(_ e: BatchEntry) -> Bool { e.at > 0 && now() - e.at < Self.days * 86_400 }

    /// The comments of a conversation, in order; empty when there are none, they are too old or cannot be read.
    public func items(_ conversation: String) -> [BatchItem] {
        let key = Self.prefix + conversation
        var entry: BatchEntry?
        if let data = storage.get(key) { entry = try? JSONDecoder().decode(BatchEntry.self, from: data) } else { entry = held[key] }
        guard let e = entry, alive(e) else { return [] }
        return e.items
    }

    /// Keeps the comments; an empty list removes the entry.
    public func put(_ conversation: String, _ items: [BatchItem]) {
        let key = Self.prefix + conversation
        if items.isEmpty { drop(conversation); return }
        let fresh = self.items(conversation).isEmpty
        let entry = BatchEntry(items: items, at: now())
        if items.reduce(0, { $0 + $1.typed.utf16.count + $1.pointer.utf16.count }) <= Self.maxText, let data = try? JSONEncoder().encode(entry) {
            do { try storage.set(key, data); held[key] = nil; if fresh { prune() }; return } catch { /* refused: held in memory */ }
        } else { storage.remove(key) }
        held[key] = entry
    }

    public func drop(_ conversation: String) {
        let key = Self.prefix + conversation
        held[key] = nil
        storage.remove(key)
    }

    /// A conversation's session id changed (`/clear`): the comments move to the newest id. Comments already there stay, after the moved ones.
    public func move(from old: String, to new: String) {
        guard old != new else { return }
        let moved = items(old)
        guard !moved.isEmpty else { return }
        put(new, moved + items(new))
        drop(old)
    }

    /// Drops what is too old or unreadable, then the oldest beyond the cap.
    public func prune() {
        var rest: [(key: String, at: Double)] = []
        for key in storage.keys() where key.hasPrefix(Self.prefix) {
            if let data = storage.get(key), let e = try? JSONDecoder().decode(BatchEntry.self, from: data), alive(e) { rest.append((key, e.at)) }
            else { storage.remove(key) }
        }
        for (key, e) in held where !alive(e) { held[key] = nil }
        rest.sort { $0.at < $1.at }
        while rest.count > Self.maxEntries { storage.remove(rest.removeFirst().key) }
    }
}
