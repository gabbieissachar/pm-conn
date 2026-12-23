// The words in the bar that are not sent yet, with their pointer, one entry per conversation (a port of `draftstore.js`): kept across a switch
// to another conversation, a reload and a restart. An entry is read each time it is asked for, an entry not written for 7 days is dropped, at
// most 50 are kept (the oldest go first), and words over 20,000 characters stay in memory only. Where the storage refuses, the entry is held
// in memory until the app closes. Foundation only: macOS and iOS.
import Foundation

public struct DraftTarget: Codable, Equatable, Sendable {
    /// What the chip says: `Reply to <name> · 14:02`, `About a step · <name> · 14:02`.
    public var title: String
    /// The text that goes before the words: the pointer, with its passage.
    public var pointer: String
    /// The passage the pointer quotes (shown on the chip); empty when none.
    public var passage: String
    /// The pointer without its passage (`Re your reply at 14:02 ("opening"): `), which a batch needs to name one reply once; nil for a draft kept before.
    public var bare: String?
    public init(title: String, pointer: String, passage: String = "", bare: String? = nil) { self.title = title; self.pointer = pointer; self.passage = passage; self.bare = bare }
}

public struct Draft: Codable, Equatable, Sendable {
    public var text: String
    /// The session id the conversation had when this was written (it moves on with a `/clear`).
    public var sid: String
    public var target: DraftTarget?
    /// When it was written, seconds since the epoch.
    public var at: Double
    public init(text: String, sid: String, target: DraftTarget? = nil, at: Double = 0) { self.text = text; self.sid = sid; self.target = target; self.at = at }
}

/// Where entries are kept: the app's defaults, or memory for a test.
public protocol DraftStorage: AnyObject {
    func get(_ key: String) -> Data?
    func set(_ key: String, _ value: Data) throws
    func remove(_ key: String)
    func keys() -> [String]
}

public final class MemoryDraftStorage: DraftStorage {
    public var items: [String: Data] = [:]
    /// A test's switch: refuse every write, as a full or blocked storage does.
    public var refuses = false
    public init() {}
    public func get(_ key: String) -> Data? { items[key] }
    public func set(_ key: String, _ value: Data) throws { if refuses { throw CocoaError(.fileWriteOutOfSpace) }; items[key] = value }
    public func remove(_ key: String) { items[key] = nil }
    public func keys() -> [String] { Array(items.keys) }
}

public final class DefaultsDraftStorage: DraftStorage {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public func get(_ key: String) -> Data? { defaults.data(forKey: key) }
    public func set(_ key: String, _ value: Data) throws { defaults.set(value, forKey: key) }
    public func remove(_ key: String) { defaults.removeObject(forKey: key) }
    public func keys() -> [String] { defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(DraftStore.prefix) || $0.hasPrefix(BatchStore.prefix) } }
}

public final class DraftStore {
    public static let prefix = "conn.reader.draft:"
    public static let days = 7.0
    public static let maxEntries = 50
    public static let maxText = 20_000

    /// Where entries are kept; the batch store (slice D2) keeps its own entries beside the drafts.
    public let storage: DraftStorage
    private let now: () -> Double
    private var held: [String: Draft] = [:]

    public init(storage: DraftStorage, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) { self.storage = storage; self.now = now }

    private func alive(_ d: Draft) -> Bool { d.at > 0 && now() - d.at < Self.days * 86_400 }

    /// The draft of a conversation, or nil when there is none, it is too old or it cannot be read.
    public func draft(_ conversation: String) -> Draft? {
        let key = Self.prefix + conversation
        var entry: Draft?
        var fromStorage = false
        if let data = storage.get(key) { entry = try? JSONDecoder().decode(Draft.self, from: data); fromStorage = true }
        if !fromStorage { entry = held[key] }
        guard let e = entry, alive(e) else { return nil }
        return e
    }

    /// Keeps `draft` for the conversation; an empty one with no pointer removes the entry.
    public func put(_ conversation: String, _ draft: Draft) {
        let key = Self.prefix + conversation
        if draft.text.isEmpty && draft.target == nil { drop(conversation); return }
        let fresh = self.draft(conversation) == nil
        var value = draft
        value.at = now()
        if value.text.utf16.count <= Self.maxText, let data = try? JSONEncoder().encode(value) {
            do { try storage.set(key, data); held[key] = nil; if fresh { prune() }; return } catch { /* refused: held in memory */ }
        } else { storage.remove(key) }
        held[key] = value
    }

    public func drop(_ conversation: String) {
        let key = Self.prefix + conversation
        held[key] = nil
        storage.remove(key)
    }

    /// Drops what is too old or unreadable, then the oldest beyond the cap.
    public func prune() {
        var rest: [(key: String, at: Double)] = []
        for key in storage.keys() where key.hasPrefix(Self.prefix) {
            if let data = storage.get(key), let d = try? JSONDecoder().decode(Draft.self, from: data), alive(d) { rest.append((key, d.at)) }
            else { storage.remove(key) }
        }
        for (key, d) in held where !alive(d) { held[key] = nil }
        rest.sort { $0.at < $1.at }
        while rest.count > Self.maxEntries { storage.remove(rest.removeFirst().key) }
    }
}
