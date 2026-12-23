// The rules of the @ list (a port of `mention.js`, the reader page's `readerMention`): what counts as an @word at the caret, which registered sessions
// match and in what order, what a key does while the list is open, what a pick inserts and what the list says when it has no row. The view draws
// the list; `RegisteredSessions` reads the names. Offsets are UTF-16 units, the unit of the text views' `NSRange` and of the page's strings.
// Foundation only: macOS and iOS.
import Foundation

/// The @word the caret is in or just after. `start` is the @'s place, `end` the caret, `query` the letters between them, `word` all the letters of
/// the name (the ones after the caret too, so a caret that moves inside a word still has the same word).
public struct MentionToken: Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var query: String
    public var word: String
}

/// A session registered with `fm-session register`, as the reader lists it.
public struct MentionSession: Equatable, Sendable {
    public var name: String
    public var harness: String
    public var live: Bool
    public var pending: Int
    public init(name: String, harness: String = "claude", live: Bool = false, pending: Int = 0) { self.name = name; self.harness = harness; self.live = live; self.pending = pending }
}

/// A row of the list: the session and the matched stretch of its name (`from` to `to`, in UTF-16 units), for the view to mark.
public struct MentionRow: Equatable, Sendable {
    public var name: String
    public var harness: String
    public var live: Bool
    public var pending: Int
    public var from: Int
    public var to: Int
}

public enum Mention {
    /// fm-session names are letters, digits, dot, dash and underscore, starting with a letter or digit, at most 64 long.
    public static let maxName = 64
    /// The list is for a person to choose from, and a few hundred names is already a wall.
    public static let maxRows = 200

    private static func isNameChar(_ u: UInt16) -> Bool {
        (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x2E || u == 0x2D || u == 0x5F
    }

    /// What may stand just before the @: a space, a line break or an opening bracket or quote, so an address (a@b.example) and a command
    /// (git@host:path) never open the list.
    private static func isBeforeAt(_ u: UInt16) -> Bool {
        if u == 0x28 || u == 0x5B || u == 0x7B || u == 0x22 || u == 0x27 { return true }
        guard let s = Unicode.Scalar(u) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(s)
    }

    /// The @word at `caret` (a UTF-16 offset; nil or out of range is taken as the end or the start), or nil when the caret is not in one.
    public static func find(_ text: String?, caret: Int? = nil) -> MentionToken? {
        let s = Array((text ?? "").utf16)
        let end = max(0, min(caret ?? s.count, s.count))
        var i = end
        while i > 0 && isNameChar(s[i - 1]) { i -= 1 }
        if i == 0 || s[i - 1] != 0x40 { return nil }
        let start = i - 1
        if end - i > maxName { return nil }
        if start > 0 && !isBeforeAt(s[start - 1]) { return nil }
        var j = end
        while j < s.count && isNameChar(s[j]) { j += 1 }
        return MentionToken(start: start, end: end, query: String(utf16CodeUnits: Array(s[i..<end]), count: end - i), word: String(utf16CodeUnits: Array(s[i..<j]), count: j - i))
    }

    /// The place of `q` inside a name where it starts a word (the start, or after a dash, dot or underscore), or nil.
    private static func wordStart(_ low: NSString, _ q: String) -> Int? {
        var from = 0
        while from <= low.length {
            let r = low.range(of: q, options: [], range: NSRange(location: from, length: low.length - from))
            if r.location == NSNotFound { return nil }
            if r.location == 0 { return 0 }
            let before = low.character(at: r.location - 1)
            if before == 0x2D || before == 0x2E || before == 0x5F { return r.location }
            from = r.location + 1
        }
        return nil
    }

    private static func compare(_ a: String, _ b: String) -> Bool { Array(a.utf16).lexicographicallyPrecedes(Array(b.utf16)) }

    /// The sessions that match what was typed, best first. Case does not matter. An exact name, then names that start with it, then names with a word
    /// that starts with it (`res` finds `co-op-research`), then names that contain it; inside one kind, live sessions first, then by name. Nothing
    /// typed lists every session the same way.
    public static func rank(_ sessions: [MentionSession], query: String?) -> [MentionRow] {
        let q = (query ?? "").lowercased()
        let qLength = q.utf16.count
        struct Found { var row: MentionRow; var tier: Int; var low: String; var order: Int }
        var found: [Found] = []
        for (order, s) in sessions.enumerated() where !s.name.isEmpty {
            let low = s.name.lowercased()
            let ns = low as NSString
            var tier = 0, from = 0
            if !q.isEmpty {
                if low == q { tier = 0 }
                else if low.hasPrefix(q) { tier = 1 }
                else if let w = wordStart(ns, q) { tier = 2; from = w }
                else {
                    let r = ns.range(of: q)
                    if r.location == NSNotFound { continue }
                    tier = 3; from = r.location
                }
            }
            found.append(Found(row: MentionRow(name: s.name, harness: s.harness, live: s.live, pending: max(0, s.pending), from: from, to: from + qLength), tier: tier, low: low, order: order))
        }
        found.sort {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.row.live != $1.row.live { return $0.row.live }
            if $0.low != $1.low { return compare($0.low, $1.low) }
            return $0.order < $1.order
        }
        return found.prefix(maxRows).map(\.row)
    }

    /// What the box holds after a pick: the @word replaced by `@name` and a space, unless a space or line break already follows. Text after the
    /// caret stays. `caret` is where the caret goes; `inserted` is what replaces the @word.
    public static func insert(_ text: String, token: MentionToken, name: String) -> (text: String, caret: Int, inserted: String) {
        let s = Array(text.utf16)
        let after = Array(s[min(token.end, s.count)...])
        var follows = false
        if let u = after.first, let sc = Unicode.Scalar(u), CharacterSet.whitespacesAndNewlines.contains(sc) { follows = true }
        let inserted = "@" + name + (!after.isEmpty && follows ? "" : " ")
        let head = String(utf16CodeUnits: Array(s[0..<min(token.start, s.count)]), count: min(token.start, s.count))
        let tail = String(utf16CodeUnits: after, count: after.count)
        return (head + inserted + tail, token.start + inserted.utf16.count, inserted)
    }

    // MARK: Keys

    /// A key as the rules read it: the page's `key` names (`Enter`, `Tab`, `Escape`, `ArrowDown`, `ArrowUp`, a letter) and the modifiers.
    public struct Press: Equatable, Sendable {
        public var key: String
        public var shift = false, ctrl = false, meta = false, alt = false
        /// An input method is composing: no key belongs to the list.
        public var composing = false
        public init(_ key: String, shift: Bool = false, ctrl: Bool = false, meta: Bool = false, alt: Bool = false, composing: Bool = false) {
            self.key = key; self.shift = shift; self.ctrl = ctrl; self.meta = meta; self.alt = alt; self.composing = composing
        }
    }

    public enum KeyAction: String, Sendable { case next, prev, pick, close }

    /// What a key does while the list is open, or nil (the box keeps the key: it sends, adds to the batch, moves the caret). A list with no row to
    /// choose only answers Escape, so Enter still sends a message whose @word matched nothing. Shift, Cmd and Ctrl with Enter keep their own
    /// meaning in the box. Ctrl+N and Ctrl+P go down and up, as in a Mac text field's lists.
    public static func keyAction(open: Bool, rows: Int, _ e: Press) -> KeyAction? {
        if !open || e.composing || e.alt { return nil }
        let bare = !e.shift && !e.ctrl && !e.meta
        if e.key == "Escape" { return bare ? .close : nil }
        if rows == 0 { return nil }
        if e.key == "ArrowDown" && bare { return .next }
        if e.key == "ArrowUp" && bare { return .prev }
        if (e.key == "Enter" || e.key == "Tab") && bare { return .pick }
        if e.ctrl && !e.meta && !e.shift && (e.key == "n" || e.key == "p") { return e.key == "n" ? .next : .prev }
        return nil
    }

    /// The highlighted row after a move, going round at the ends.
    public static func move(_ index: Int, count: Int, _ action: String) -> Int {
        if count == 0 { return -1 }
        if action == "next" { return (index + 1) % count }
        if action == "prev" { return (index - 1 + count) % count }
        return max(0, min(index, count - 1))
    }

    // MARK: What the list says

    public struct EmptyState: Equatable, Sendable {
        public var loading = false, slow = false, reading = false, available = true
        public var reason = ""
        public var total = 0
        public var query = ""
        public init(loading: Bool = false, slow: Bool = false, reading: Bool = false, available: Bool = true, reason: String = "", total: Int = 0, query: String = "") {
            self.loading = loading; self.slow = slow; self.reading = reading; self.available = available; self.reason = reason; self.total = total; self.query = query
        }
    }

    /// What the list says when it has no row.
    public static func emptyText(_ s: EmptyState) -> String {
        if s.loading { return s.slow ? "Still reading the registered sessions, fm-session is slow right now\u{2026}" : "Loading registered sessions\u{2026}" }
        if !s.available { return s.reason.isEmpty ? "The registered sessions could not be read." : s.reason }
        let more = s.reading ? " Looking for newer ones\u{2026}" : ""
        if s.total == 0 { return "No session is registered. A session registers with fm-session register." + more }
        return "No registered session matches @\(s.query)." + more
    }

    /// What a screen reader says for a row.
    public static func describe(_ row: MentionRow) -> String { "\(row.name), \(row.harness.isEmpty ? "session" : row.harness), \(row.live ? "live" : "not live")" }

    // MARK: The reader's answer

    /// The names in a `registered-sessions` answer. A row with no usable name is skipped; `live` is true only for a JSON true, a missing harness
    /// is empty and a pending count below one is zero.
    public static func sessions(from rows: Any?) -> [MentionSession] {
        guard let list = rows as? [Any] else { return [] }
        return list.compactMap { item -> MentionSession? in
            guard let o = item as? [String: Any], let name = o["name"] as? String, !name.isEmpty else { return nil }
            let pending = (o["pending"] as? NSNumber).map { $0.doubleValue > 0 ? Int($0.doubleValue) : 0 } ?? 0
            return MentionSession(name: name, harness: o["harness"] as? String ?? "", live: (o["live"] as? Bool) == true, pending: pending)
        }
    }
}
