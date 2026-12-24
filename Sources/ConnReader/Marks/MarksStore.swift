// The marks of slice C3 as plain data: a pin, a hidden part and a queued reply, as the reader's own stores keep them (`pinstore.js`,
// `replyqueuestore.js`, and the page's `pins.js` and `replyqueue.js`). The reader keeps each list in a small owner-only file by turn id and never
// with the text, and answers every read and every change with `{ status, rev, <list> }`. This file reads those answers, works out the per-turn
// keys the text is built with, and writes the bodies of the changes. It talks to nothing: `MarksModel` does that. Foundation only: macOS and iOS.
import Foundation

/// Which part of a turn a mark is on. The raw value is the key's suffix (`<turn id>:in`, `<turn id>:reply`).
public enum MarkPart: String, Sendable, CaseIterable {
    case message = "in"
    case reply

    /// The name `ReaderModel.isHidden` takes.
    public var name: String { self == .message ? "message" : "reply" }
}

/// The three kinds of mark and the reader route each is kept at.
public enum MarkKind: String, Sendable, CaseIterable {
    case pin, hide, queue

    public var route: String {
        switch self { case .pin: return "pins"; case .hide: return "hidden"; case .queue: return "reply-queue" }
    }

    /// Where a mark of a conversation on `machine` is kept: pins and hidden parts on that machine, as stars are, and the read-later queue on this
    /// Mac, as the page keeps it (nil: this Mac).
    public func keptOn(_ machine: String?) -> String? { self == .queue ? nil : machine }
}

/// A pin or a hidden part: the turn's key, the conversation it is in, when the part was written, when it was marked, a pin's short label, and the
/// machine that keeps it (nil: this Mac).
public struct Mark: Equatable, Sendable {
    public let key: String
    public let conv: String
    /// When the message was written, or the reply (seconds).
    public let at: Double
    /// When it was pinned or hidden (seconds).
    public let stamp: Double
    public let description: String?
    public let machine: String?

    public init(key: String, conv: String, at: Double, stamp: Double = 0, description: String? = nil, machine: String? = nil) {
        self.key = key; self.conv = conv; self.at = at; self.stamp = stamp; self.description = description; self.machine = machine
    }

    /// The turn's id and the part: nil when the key is not `<id>:in` or `<id>:reply`.
    public var parts: (uid: String, part: MarkPart)? { MarksStore.split(key) }
    public var uid: String { parts?.uid ?? "" }
    public var part: MarkPart { parts?.part ?? .message }
}

/// A reply set aside to read later. `queued` is the store's own stamp in **milliseconds** (the queue's clock is `Date.now()`, the pins' is seconds).
public struct QueueItem: Equatable, Sendable {
    public let key: String
    public let at: Double
    public let queued: Double
    public init(key: String, at: Double, queued: Double) { self.key = key; self.at = at; self.queued = queued }
    public var uid: String { MarksStore.split(key)?.uid ?? "" }
}

/// A starred conversation as the reader lists it: its id, when it was starred, and the machine that keeps the star (nil: this Mac).
public struct Star: Equatable, Sendable {
    public let conv: String
    public let starred: Double
    public let machine: String?
    public init(conv: String, starred: Double = 0, machine: String? = nil) { self.conv = conv; self.starred = starred; self.machine = machine }
}

/// One conversation's queue as the store keeps it.
public struct QueueEntry: Equatable, Sendable {
    public let conv: String
    public let items: [QueueItem]
    public let at: Double
    public init(conv: String, items: [QueueItem], at: Double = 0) { self.conv = conv; self.items = items; self.at = at }
}

/// The three lists with the revision each was read at. `rev` is -1 until a list has been read.
public struct MarksStore: Equatable, Sendable {
    public var pins: [Mark] = []
    public var pinsRev = -1
    public var hidden: [Mark] = []
    public var hiddenRev = -1
    public var queues: [QueueEntry] = []
    public var queueRev = -1

    public init() {}

    // MARK: The stores' own limits (`pinstore.js`, `replyqueuestore.js`)

    public static let maxPins = 1000
    public static let maxHidden = 5000
    public static let maxQueued = 200
    public static let maxDescription = 80
    /// Replies sent in one restore: each item is about 100 bytes, and the reader refuses a body over 16 KB.
    public static let restoreChunk = 50

    // MARK: Keys

    /// `<id>:in` or `<id>:reply` with an id of the store's own shape (`[0-9A-Za-z_-]{8,80}`).
    public static func split(_ key: String) -> (uid: String, part: MarkPart)? {
        for part in MarkPart.allCases where key.hasSuffix(":" + part.rawValue) {
            let uid = String(key.dropLast(part.rawValue.count + 1))
            guard validUID(uid) else { return nil }
            return (uid, part)
        }
        return nil
    }

    public static func key(_ uid: String, _ part: MarkPart) -> String { uid + ":" + part.rawValue }

    /// The store refuses an id outside `[0-9A-Za-z_-]{8,80}`: a turn with another id can carry no mark.
    public static func validUID(_ uid: String) -> Bool {
        let n = uid.utf8.count
        guard n >= 8, n <= 80 else { return false }
        return uid.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F || $0 == 0x2D }
    }

    /// A conversation id as the stores take it: `[0-9A-Za-z_-]{1,64}`.
    public static func validConv(_ conv: String) -> Bool {
        let n = conv.utf8.count
        guard n >= 1, n <= 64 else { return false }
        return conv.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F || $0 == 0x2D }
    }

    // MARK: Reading an answer

    private static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    private static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { let d = n.doubleValue; return d.isFinite ? d : nil }
        return nil
    }

    /// A pin or hidden item, or nil when the store would not have written it.
    static func mark(_ raw: Any, stampField: String) -> Mark? {
        guard let o = raw as? [String: Any], let key = o["key"] as? String, split(key) != nil, let conv = o["conv"] as? String, validConv(conv),
              let at = number(o["at"]), let stamp = number(o[stampField]) else { return nil }
        var description: String?
        if let d = o["description"] { guard let s = d as? String, units(s) <= maxDescription, !s.contains("\n"), !s.contains("\r") else { return nil }; description = s }
        // An item that names a machine which is no machine id is left out: read as none, it would be taken for this Mac's own.
        var machine: String?
        if let m = o["machine"] { guard let s = m as? String, ObjectPath.validMachine(s) else { return nil }; machine = s }
        return Mark(key: key, conv: conv, at: at, stamp: stamp, description: description, machine: machine)
    }

    static func queueItem(_ raw: Any) -> QueueItem? {
        guard let o = raw as? [String: Any], let key = o["key"] as? String, let p = split(key), p.part == .reply, let at = number(o["at"]), let queued = number(o["queued"]) else { return nil }
        return QueueItem(key: key, at: at, queued: queued)
    }

    /// What a read or a change of one kind answered: the list and its revision, or nil when the body is not that store's answer (an error body, a
    /// page, a list of another shape). Items the store would not hold are left out, as the store leaves them out when it loads.
    public enum Answer: Equatable, Sendable {
        case marks(rev: Int, [Mark])
        case queues(rev: Int, [QueueEntry])
    }

    public static func answer(_ kind: MarkKind, _ data: Data) -> Answer? {
        guard let o = object(data), (o["status"] as? String) != "error", let rev = (o["rev"] as? NSNumber)?.intValue, rev >= 0 else { return nil }
        switch kind {
        case .pin, .hide:
            guard let raw = o[kind == .pin ? "pins" : "hidden"] as? [Any] else { return nil }
            return .marks(rev: rev, raw.compactMap { mark($0, stampField: kind == .pin ? "pinned" : "hidden") })
        case .queue:
            guard let raw = o["queues"] as? [Any] else { return nil }
            let entries: [QueueEntry] = raw.compactMap { q in
                guard let q = q as? [String: Any], let conv = q["conv"] as? String, validConv(conv), let items = q["items"] as? [Any] else { return nil }
                return QueueEntry(conv: conv, items: items.compactMap(queueItem), at: number(q["at"]) ?? 0)
            }
            return .queues(rev: rev, entries)
        }
    }

    /// The stars an answer lists, the newest first (the order the page shows them in), or nil when it lists none. One that names a machine which
    /// is no machine id is left out, as a mark is.
    public static func stars(_ data: Data) -> [Star]? {
        guard let raw = object(data)?["stars"] as? [Any] else { return nil }
        let stars: [Star] = raw.compactMap { s in
            guard let o = s as? [String: Any], let conv = o["conv"] as? String else { return nil }
            var machine: String?
            if let m = o["machine"] { guard let s = m as? String, ObjectPath.validMachine(s) else { return nil }; machine = s }
            return Star(conv: conv, starred: number(o["starred"]) ?? 0, machine: machine)
        }
        return stars.enumerated().sorted { ($0.element.starred, $1.offset) > ($1.element.starred, $0.offset) }.map(\.element)
    }

    /// The item a queue change answered with (`added`, `removed`), and the items of `cleared`.
    public static func queueItems(_ data: Data, field: String) -> [QueueItem] {
        guard let o = object(data) else { return [] }
        if let one = o[field] as? [String: Any], let i = queueItem(one) { return [i] }
        return (o[field] as? [Any])?.compactMap(queueItem) ?? []
    }

    /// Takes an answer in. Returns whether the list changed. A read is taken whatever its revision (a reader that lost its file starts again from 0);
    /// the model drops a read that started before a write finished, which is what could make one older.
    @discardableResult
    public mutating func apply(_ a: Answer, kind: MarkKind) -> Bool {
        switch a {
        case .marks(let rev, let list):
            if kind == .pin { let changed = pins != list || pinsRev != rev; pins = list; pinsRev = rev; return changed }
            let changed = hidden != list || hiddenRev != rev; hidden = list; hiddenRev = rev; return changed
        case .queues(let rev, let list):
            let changed = queues != list || queueRev != rev; queues = list; queueRev = rev; return changed
        }
    }

    // MARK: What the text is built with

    /// The keys of each turn's marks: `pinned:in`, `pinned:reply`, `hidden:in`, `hidden:reply` (a hidden part that is not drawn) or
    /// `hiddenshown:in`, `hiddenshown:reply` (hidden, and the hidden are on show), `queued:reply` and `queuepos:<place>of<count>`. By turn id. `ids` limits them to the marks kept
    /// under one conversation's session ids (the page lists a conversation's marks by them), a conversation that runs on `machine` (nil: this
    /// Mac); nil `ids` takes every mark.
    public func keys(showHidden: Bool, in ids: [String]? = nil, machine: String? = nil) -> [String: Set<String>] {
        func mine(_ conv: String) -> Bool { ids?.contains(conv) ?? true }
        func kept(_ m: Mark) -> Bool { ids == nil || (mine(m.conv) && Self.counts(m, on: machine)) }
        var out: [String: Set<String>] = [:]
        for m in pins where kept(m) { if let p = m.parts { out[p.uid, default: []].insert("pinned:" + p.part.rawValue) } }
        for m in hidden where kept(m) { if let p = m.parts { out[p.uid, default: []].insert((showHidden ? "hiddenshown:" : "hidden:") + p.part.rawValue) } }
        // A queued reply also has its place in its conversation's queue, oldest first (`queuepos:2of5`: the page's chip "Queued · 2 of 5").
        for q in queues where mine(q.conv) {
            let order = q.items.sorted { $0.queued < $1.queued }
            for (n, i) in order.enumerated() where !i.uid.isEmpty { out[i.uid, default: []].formUnion(["queued:reply", "queuepos:\(n + 1)of\(order.count)"]) }
        }
        return out
    }

    public func isHidden(uid: String, part: MarkPart) -> Bool { hidden.contains { $0.key == MarksStore.key(uid, part) } }
    public func isPinned(_ key: String) -> Bool { pins.contains { $0.key == key } }

    /// Whether a mark counts for a conversation that runs on `machine` (nil: this Mac): it names no machine, or that one. One of another machine
    /// never counts, whatever conversation id it names (the page's rule for its hidden list, taken for pins too).
    public static func counts(_ m: Mark, on machine: String?) -> Bool { m.machine == nil || m.machine == machine }

    /// This conversation's items, by the session ids it has had (`conv` is any of them) and the machine it runs on.
    public func pins(in ids: [String], machine: String? = nil) -> [Mark] { pins.filter { ids.contains($0.conv) && Self.counts($0, on: machine) } }
    public func hidden(in ids: [String], machine: String? = nil) -> [Mark] { hidden.filter { ids.contains($0.conv) && Self.counts($0, on: machine) } }

    /// The queue of a conversation as the page reads it: the items of every queue under one of its ids, each key once (the oldest stamp), oldest
    /// reply first (`replyqueue.js` `items`).
    public func queue(in ids: [String]) -> [QueueItem] {
        var seen: [String: QueueItem] = [:]
        for q in queues where ids.contains(q.conv) {
            for i in q.items { if let have = seen[i.key], have.queued <= i.queued { continue }; seen[i.key] = i }
        }
        return seen.values.sorted { a, b in a.at != b.at ? a.at < b.at : a.queued != b.queued ? a.queued < b.queued : a.key < b.key }
    }

    // MARK: A pin's one-line description (`pins.js`, `pinDefaultDescription`)

    /// A line of the text with its list and quote marks and its emphasis taken off, spaces joined.
    static func plainLine(_ line: Substring) -> String {
        var s = String(line)
        while let f = s.unicodeScalars.first, CharacterSet.whitespacesAndNewlines.contains(f) || "#>*-0123456789.)|".unicodeScalars.contains(f) { s.unicodeScalars.removeFirst() }
        s = s.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "_", with: "")
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A greeting alone on a line says nothing about the message (`hi`, `Hello,` and `Good morning!`). The page also skips a line that is only the
    /// owner's own first name; a name is not kept in this code, so that one case is not ported.
    static func isGreeting(_ line: String) -> Bool {
        line.range(of: #"^(?:(?:hi|hello|hey|dear)[!,.?:;]?|good\s+(?:morning|afternoon|evening)[!,.?:;]?)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The first line that says something, or "(no text)".
    public static func defaultDescription(_ text: String) -> String {
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = plainLine(raw)
            if !line.isEmpty && !isGreeting(line) { return line }
        }
        return "(no text)"
    }

    /// What a pin row says: The owner's label, else the first line that says something, cut at `limit` characters.
    public static func description(of pin: Mark?, text: String, limit: Int = 160) -> String {
        let own = pin?.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let line = own.isEmpty ? defaultDescription(text) : own
        return line.count > limit ? String(line.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}" : line
    }

    /// What the store counts as a description's length: UTF-16 units, as JavaScript's `length` does (an emoji is two).
    public static func units(_ s: String) -> Int { s.utf16.count }

    /// The longest start of `s` the store takes as a description: whole characters, at most 80 UTF-16 units.
    public static func clipped(_ s: String) -> String {
        var out = ""
        var n = 0
        for ch in s { let u = ch.utf16.count; if n + u > maxDescription { break }; out.append(ch); n += u }
        return out
    }

    /// What the owner typed, made one line of at most 80 characters (the store refuses more): spaces and line breaks become one space, and the end is cut.
    public static func normalizedDescription(_ typed: String) -> String {
        let one = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return units(one) > maxDescription ? clipped(one).trimmingCharacters(in: .whitespaces) : one
    }

    /// A queue row's snippet (`replyqueue.js` `snippet`): the first two lines that say something, joined, cut at 160 characters.
    public static func snippet(_ text: String, limit: Int = 160) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(plainLine).filter { !$0.isEmpty }
        let joined = lines.prefix(2).joined(separator: " \u{00B7} ")
        if joined.isEmpty { return "(no text)" }
        return joined.count > limit ? String(joined.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}" : joined
    }

    // MARK: The bodies of the changes

    // A change of a far conversation's pins or hidden parts names its `machine`, and the reader forwards it there. The queue's changes never do.

    private static func on(_ machine: String?, _ body: [String: Any]) -> [String: Any] {
        guard let machine else { return body }
        return body.merging(["machine": machine]) { _, new in new }
    }

    public static func pinBody(key: String, conv: String, at: Double, machine: String? = nil) -> [String: Any] {
        on(machine, ["op": "pin", "key": key, "conv": conv, "at": at])
    }
    public static func describeBody(key: String, description: String, machine: String? = nil) -> [String: Any] {
        on(machine, ["op": "describe", "key": key, "description": normalizedDescription(description)])
    }
    public static func unpinBody(key: String, machine: String? = nil) -> [String: Any] { on(machine, ["op": "unpin", "key": key]) }
    public static func hideBody(key: String, conv: String, at: Double, machine: String? = nil) -> [String: Any] {
        on(machine, ["op": "hide", "key": key, "conv": conv, "at": at])
    }
    public static func unhideBody(key: String, machine: String? = nil) -> [String: Any] { on(machine, ["op": "unhide", "key": key]) }
    public static func queueAddBody(conv: String, ids: [String], key: String, at: Double) -> [String: Any] { ["op": "add", "conv": conv, "ids": ids, "key": key, "at": at] }
    public static func queueRemoveBody(conv: String, ids: [String], key: String) -> [String: Any] { ["op": "remove", "conv": conv, "ids": ids, "key": key] }
    public static func queueClearBody(conv: String, ids: [String]) -> [String: Any] { ["op": "clear", "conv": conv, "ids": ids] }
    public static func queueRestoreBody(conv: String, ids: [String], items: [QueueItem]) -> [String: Any] {
        ["op": "restore", "conv": conv, "ids": ids, "items": items.map { ["key": $0.key, "at": $0.at, "queued": $0.queued] as [String: Any] }]
    }
}
