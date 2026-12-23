// What a reader has unfolded, kept between launches (slice F1, ROADMAP N119): per conversation, the turns that have parts open and the keys of
// those parts (`reply`, `message`, `earlier`, `run:<n>`, `run:<n>:all`, `note:<n>`). Keys only: no text of any conversation, and never in the build
// cache. Foundation only: macOS and iOS.
import Foundation

/// Where the open parts are kept. The model reads one conversation at its first open and writes after a change; the keys any other part of
/// the reader carries in a turn's open set (marks and task overlays that come from the server) are not fold keys and never reach it.
public protocol OpenStateStore: AnyObject {
    /// The turns of a conversation that had parts open, oldest change first. Nothing for a conversation that is not kept.
    func load(conversation: String) -> [(turn: String, keys: Set<String>)]
    /// Replaces what is kept for a conversation (oldest change first; nothing removes it).
    func save(conversation: String, open: [(turn: String, keys: Set<String>)])
}

public enum OpenKeys {
    /// A key of a part that folds: `reply`, `message`, `earlier`, `run:<n>`, `run:<n>:all`, `note:<n>`, and a wake-up's `fold` (its row opened) and `wakerun` (the run that begins at the turn,
    /// opened; slice Q6). Anything else (a mark, a task overlay, a hostile
    /// string) is not one.
    public static func isFold(_ k: String) -> Bool {
        guard ReaderAction.validKey(k) else { return false }
        func number(_ s: Substring) -> Bool { !s.isEmpty && s.utf8.count <= 6 && s.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }
        if k == "reply" || k == "message" || k == "earlier" || k == "fold" || k == "wakerun" { return true }
        if k.hasPrefix("note:") { return number(k.dropFirst(5)) }
        if k.hasPrefix("run:") {
            let rest = k.dropFirst(4)
            if rest.hasSuffix(":all") { return number(rest.dropLast(4)) }
            return number(rest)
        }
        return false
    }

    /// A conversation or turn id: bounded, with no control character.
    static func isId(_ s: String) -> Bool { !s.isEmpty && s.utf8.count <= 200 && !s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } }
}

/// The store the Mac and the iPhone app use: one JSON value in the user defaults, `conn.reader.open`:
/// `{"v":1,"c":{"<conversation>":{"at":<seconds>,"t":[{"id":"<turn>","k":["reply"]}, ...]}}}`.
/// At most 60 conversations (the least recently used leave first), 200 turns each (the newest changes), 100 keys a turn.
public final class DefaultsOpenStateStore: OpenStateStore {
    public static let key = "conn.reader.open"
    public static let maxConversations = 60
    public static let maxTurns = 200
    public static let maxKeys = 100

    struct Turn: Codable, Equatable { var id: String; var k: [String] }
    struct Conversation: Codable, Equatable { var at: Double; var t: [Turn] }
    struct Blob: Codable { var v = 1; var c: [String: Conversation] = [:] }

    let defaults: UserDefaults
    let now: () -> Date
    /// How many times this store wrote (for a test of the delay).
    public private(set) var writes = 0

    public init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) { self.defaults = defaults; self.now = now }

    private func blob() -> Blob {
        guard let data = defaults.data(forKey: Self.key), let b = try? JSONDecoder().decode(Blob.self, from: data), b.v == 1 else { return Blob() }
        return b
    }

    private func write(_ b: Blob) {
        if let data = try? JSONEncoder().encode(b) { defaults.set(data, forKey: Self.key); writes += 1 }
    }

    /// The turns with their fold keys as they are kept: every id and key checked again, so a damaged or hostile value reads back as less.
    private static func clean(_ turns: [Turn]) -> [Turn] {
        var out: [Turn] = []
        var seen = Set<String>()
        for t in turns where OpenKeys.isId(t.id) && !seen.contains(t.id) {
            let keys = Array(Set(t.k.filter(OpenKeys.isFold))).sorted().prefix(maxKeys)
            if !keys.isEmpty { out.append(Turn(id: t.id, k: Array(keys))); seen.insert(t.id) }
        }
        return Array(out.suffix(maxTurns))
    }

    public func load(conversation: String) -> [(turn: String, keys: Set<String>)] {
        guard OpenKeys.isId(conversation), let c = blob().c[conversation] else { return [] }
        return Self.clean(c.t).map { ($0.id, Set($0.k)) }
    }

    public func save(conversation: String, open: [(turn: String, keys: Set<String>)]) {
        guard OpenKeys.isId(conversation) else { return }
        var b = blob()
        let turns = Self.clean(open.map { Turn(id: $0.turn, k: Array($0.keys)) })
        if turns.isEmpty {
            guard b.c[conversation] != nil else { return }
            b.c[conversation] = nil
        } else {
            b.c[conversation] = Conversation(at: now().timeIntervalSince1970, t: turns)
        }
        if b.c.count > Self.maxConversations {
            for (id, _) in b.c.sorted(by: { $0.value.at < $1.value.at }).prefix(b.c.count - Self.maxConversations) { b.c[id] = nil }
        }
        write(b)
    }
}
