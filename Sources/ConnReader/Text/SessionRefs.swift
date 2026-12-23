// References to other sessions in a reply: a port of the reader page's `prototype/sessionrefs.js` (its tests are
// `setup/transcript-reader/sessionrefs.test.js`). A reply often names another session: a Herdr tab label ("fm-2026-11-06-demo-reading-output-sync-run"),
// a role ("leader-demo", "big-boss", which are tab labels too) or a session id. Each one the reader lists is a link to that conversation, by the same
// mapping the picker uses (a conversation's pane label, its ids); everything else stays text: no link that goes nowhere.
//   index(entries, skip:, rank:)   what is kept while the list is the same: label -> conversation, and id -> conversation
//   scan(text, index)              the references in prose
//   whole(text, index)             the conversation a whole inline-code span names (also by the first 8 or more characters of an id)
//   Index.signature                the label and id pairs that decide the links, so a redrawn text can tell they changed
// The scan is hand-written over UTF-16 units (the page uses a regular expression): one pass over a 3,009-turn conversation's replies has to
// cost milliseconds. `words` is the one place that reads a text; `scan` resolves what it finds, and the per-turn word sets of
// `SessionLinks.swift` keep what it could find. Foundation only: macOS and iOS.
import Foundation

enum SessionRefs {
    /// A conversation a word can name: its id and every session id it has had.
    struct Target: Equatable, Sendable {
        let id: String
        let ids: [String]
        /// What a link's tooltip calls it: the pane label, or the first 8 characters of the id when it has none.
        let name: String
    }

    struct Index: Sendable {
        /// A pane label that can be told from prose -> its conversation.
        let labels: [String: Target]
        /// A full session id -> its conversation.
        let ids: [String: Target]
        /// Every id of the conversation on screen: a reply naming itself does not link to itself.
        let skip: Set<String>
        /// What decides the links: the label and id pairs and the ids to skip. A conversation that gains a label changes it; a poll that only
        /// moved a turn count does not. A hash of the pairs, so two lists with the same pairs are equal whatever their order.
        let signature: UInt64
        /// The full ids by their first 8 characters (the part before the first dash), so the start of an id is looked up among the few ids that share
        /// its first 8 characters and not searched for among every id.
        let heads: [String: [String]]
        var any: Bool { !labels.isEmpty || !ids.isEmpty }

        static let empty = Index(labels: [:], ids: [:], skip: [])

        init(labels: [String: Target], ids: [String: Target], skip: Set<String>) {
            self.labels = labels; self.ids = ids; self.skip = skip
            var heads: [String: [String]] = [:]
            for id in ids.keys { heads[String(id.prefix(8)), default: []].append(id) }
            self.heads = heads
            var sum: UInt64 = 0
            for (k, t) in labels { sum &+= SessionRefs.hash("l", k, t.id) }
            for (k, t) in ids { sum &+= SessionRefs.hash("i", k, t.id) &+ SessionRefs.hash("n", k, t.name) }
            for k in skip { sum &+= SessionRefs.hash("s", k, "") }
            signature = sum
        }
    }

    /// A reference found in a text: where it is (UTF-16 offsets) and the conversation it names.
    struct Found: Equatable { var start: Int; var end: Int; var id: String }

    /// FNV-1a over a kind and two strings.
    static func hash(_ kind: String, _ a: String, _ b: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for s in [kind, a, b] {
            for u in s.utf8 { h ^= UInt64(u); h = h &* 0x100000001b3 }
            h ^= 0xff; h = h &* 0x100000001b3
        }
        return h
    }

    // MARK: Characters

    @inline(__always) static func isDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }
    @inline(__always) static func isAlnum(_ u: UInt16) -> Bool { isDigit(u) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) }
    @inline(__always) static func isLowerHex(_ u: UInt16) -> Bool { isDigit(u) || (u >= 0x61 && u <= 0x66) }
    @inline(__always) static func isWord(_ u: UInt16) -> Bool { isAlnum(u) || u == 0x5F }
    /// JavaScript's `\s`.
    static func isSpace(_ u: UInt16) -> Bool {
        (u >= 0x09 && u <= 0x0D) || u == 0x20 || u == 0xA0 || u == 0x1680 || (u >= 0x2000 && u <= 0x200A) || u == 0x2028 || u == 0x2029 || u == 0x202F || u == 0x205F || u == 0x3000 || u == 0xFEFF
    }

    // MARK: What can be a reference

    /// A label that can be told from prose: letters, digits, "_" and "-", at least 6 characters, a letter or digit at each end, and a "-" or "_"
    /// in it. "1", "personal" and "Claude Code" are labels too (a pane with no name of its own) and would match ordinary words.
    static func eligible(_ label: String) -> Bool {
        let u = Array(label.utf16)
        guard u.count >= 6, isAlnum(u[0]), isAlnum(u[u.count - 1]) else { return false }
        var dash = false
        for c in u {
            if c == 0x5F || c == 0x2D { dash = true } else if !isAlnum(c) { return false }
        }
        return dash
    }

    /// `8-4-4-4-12` lower-case hexadecimal.
    static func isUUID(_ u: ArraySlice<UInt16>) -> Bool {
        guard u.count == 36 else { return false }
        let base = u.startIndex
        for i in 0..<36 {
            let c = u[base + i]
            if i == 8 || i == 13 || i == 18 || i == 23 { if c != 0x2D { return false } } else if !isLowerHex(c) { return false }
        }
        return true
    }
    static func isUUID(_ s: String) -> Bool { isUUID(Array(s.utf16)[...]) }

    /// `[0-9a-f][0-9a-f-]{7,34}`: 8 to 35 characters.
    static func isHexWord(_ s: String) -> Bool {
        let u = Array(s.utf16)
        guard u.count >= 8, u.count <= 35, isLowerHex(u[0]) else { return false }
        return u.allSatisfy { isLowerHex($0) || $0 == 0x2D }
    }

    /// Where a word sits decides whether it is a reference: not a part of a path, an address or a file name. Before it: one of `/ \ . @ # =`.
    private static func badBefore(_ u: UInt16) -> Bool { u == 0x2F || u == 0x5C || u == 0x2E || u == 0x40 || u == 0x23 || u == 0x3D }
    /// After it: `/`, `\`, `@`, or "." and a letter or digit (a file name's extension).
    private static func badAfter(_ u: [UInt16], _ at: Int) -> Bool {
        guard at < u.count else { return false }
        let c = u[at]
        if c == 0x2F || c == 0x5C || c == 0x40 { return true }
        return c == 0x2E && at + 1 < u.count && isAlnum(u[at + 1])
    }

    /// The text before `at` (within 12 units) ends with "session" or "sessions" and some space: `\bsessions?\s+$`.
    private static func afterSessionWord(_ u: [UInt16], _ at: Int) -> Bool {
        let lo = max(0, at - 12)
        var k = at
        while k > lo, isSpace(u[k - 1]) { k -= 1 }
        guard k < at else { return false }
        func ends(_ word: String) -> Bool {
            let w = Array(word.utf16)
            guard k - w.count >= lo else { return false }
            for (i, c) in w.enumerated() {
                let x = u[k - w.count + i]
                if (x | 0x20) != c { return false }
            }
            let s = k - w.count
            return s == lo || !isWord(u[s - 1])
        }
        return ends("sessions") || ends("session")
    }

    /// The words of `u` that could name a session, after the page's rules for where a word sits: a label-shaped word, a full id, and a
    /// hexadecimal word of 8 or more characters straight after "session" (the start of an id). `token` is the word, `prefix` whether it is the
    /// last kind. A token is a run of letters, digits, "_" and "-" that starts with a letter, a digit or "_".
    static func words(in u: [UInt16], _ body: (_ start: Int, _ end: Int, _ token: String, _ prefix: Bool) -> Void) {
        let n = u.count
        var i = 0
        while i < n {
            let first = u[i]
            guard isWord(first) else { i += 1; continue }
            var j = i + 1
            var dash = first == 0x5F
            var hexish = isLowerHex(first)
            while j < n {
                let c = u[j]
                if c == 0x2D || c == 0x5F { dash = true } else if !isAlnum(c) { break }
                if !(isLowerHex(c) || c == 0x2D) { hexish = false }
                j += 1
            }
            let start = i
            i = j
            let len = j - start
            // A word that is none of the three shapes can never resolve: it is not looked at again.
            let labelShape = len >= 6 && dash && isAlnum(first) && isAlnum(u[j - 1])
            let idShape = len == 36 && isUUID(u[start..<j])
            let hexShape = len >= 8 && len <= 35 && hexish
            guard labelShape || idShape || hexShape else { continue }
            if start > 0, badBefore(u[start - 1]) { continue }
            if badAfter(u, j) { continue }
            let prefix = hexShape && afterSessionWord(u, start)
            guard labelShape || idShape || prefix else { continue }
            body(start, j, String(decoding: u[start..<j], as: UTF16.self), prefix)
        }
    }

    // MARK: The index

    /// A better conversation first: one a pane runs now, then the one with the newest turn.
    private static func better(_ a: (Int, Double), _ b: (Int, Double)) -> Bool { a.0 != b.0 ? a.0 > b.0 : a.1 > b.1 }

    /// Every id a conversation has had: its `ids`, or its own when the index lists none.
    static func allIds(_ e: LiveIndex.Entry) -> [String] { e.ids.isEmpty ? [e.id] : e.ids }

    /// The picker's rank: a conversation with a pane first (the index carries the pane's label, not whether it is live), then the newest turn.
    static func pickerRank(_ e: LiveIndex.Entry) -> (Int, Double) { (e.pane == nil || !e.paneLive ? 0 : 1, e.last) }

    /// `skip`: the ids of the conversation on screen, which a reply naming itself does not link to.
    static func index(_ entries: [LiveIndex.Entry], skip: [String] = [], rank: (LiveIndex.Entry) -> (Int, Double) = { _ in (0, 0) }) -> Index {
        let skipIds = Set(skip)
        var labels: [String: (target: Target, rank: (Int, Double))] = [:]
        var ids: [String: Target] = [:]
        var own = Set<String>()
        for e in entries where !e.id.isEmpty {
            let all = allIds(e)
            let t = Target(id: e.id, ids: all, name: e.pane.flatMap { $0.isEmpty ? nil : $0 } ?? String(e.id.prefix(8)))
            for id in all where isUUID(id) && ids[id] == nil { ids[id] = t }
            if !skipIds.isEmpty, all.contains(where: { skipIds.contains($0) }) { own.formUnion(all) }
            guard let label = e.pane, eligible(label) else { continue }
            let r = rank(e)
            if let held = labels[label], !better(r, held.rank) { continue }
            labels[label] = (t, r)
        }
        return Index(labels: labels.mapValues(\.target), ids: ids, skip: own)
    }

    private static func isOwn(_ index: Index, _ t: Target) -> Bool { t.ids.contains { index.skip.contains($0) } }

    /// The conversation a whole word names: a label, a full id, or (when `prefix`) the first 8 or more characters of exactly one id.
    static func resolve(_ token: String, _ index: Index, prefix: Bool) -> Target? {
        var s = index.labels[token]
        if s == nil, isUUID(token) { s = index.ids[token] }
        if s == nil, prefix, isHexWord(token), let near = index.heads[String(token.prefix(8))] {
            // Only the ids that share the token's first 8 characters can start with it (a token with a dash in them matches none).
            var found: [String: Target] = [:]
            for id in near where id.hasPrefix(token) || id.replacingOccurrences(of: "-", with: "").hasPrefix(token) {
                if let t = index.ids[id] { found[t.id] = t }
            }
            if found.count == 1 { s = found.first?.value }
        }
        guard let s, !isOwn(index, s) else { return nil }
        return s
    }

    /// What a stored word resolves to: a word kept with a leading "~" was read in the place where the start of an id counts.
    static func resolve(name: String, _ index: Index) -> String? { target(name: name, index)?.id }

    /// The same, with what the link's tooltip says about it.
    static func target(name: String, _ index: Index) -> Target? {
        guard index.any else { return nil }
        return name.hasPrefix("~") ? resolve(String(name.dropFirst()), index, prefix: true) : resolve(name, index, prefix: false)
    }

    // MARK: Reading a text

    /// The references in prose, by UTF-16 offsets.
    static func scan(_ text: String, _ index: Index) -> [Found] { scan(Array(text.utf16), index) }

    static func scan(_ u: [UInt16], _ index: Index) -> [Found] {
        guard index.any, !u.isEmpty else { return [] }
        var out: [Found] = []
        words(in: u) { start, end, token, prefix in
            if let t = resolve(token, index, prefix: prefix) { out.append(Found(start: start, end: end, id: t.id)) }
        }
        return out
    }

    /// The conversation a whole inline-code span names (also by the first 8 or more characters of an id), or nil: a command that holds a name stays a command.
    static func whole(_ text: String, _ index: Index) -> String? { wholeTarget(text, index)?.id }

    static func wholeTarget(_ text: String, _ index: Index) -> Target? {
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard index.any, !token.isEmpty else { return nil }
        return resolve(token, index, prefix: true)
    }

    /// The word of a whole code span that could name a session, stored the way `resolve(name:)` reads it, or nil.
    static func wholeName(_ text: String) -> String? {
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, eligible(token) || isUUID(token) || isHexWord(token) else { return nil }
        return "~" + token
    }
}
