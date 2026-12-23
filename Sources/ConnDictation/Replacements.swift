// The exact replacement table, learned from the owner's edits to dictated text (Y2 and the report's slice 1, item 4): "FM send" becomes `fm-send`.
// Deterministic and cannot drift: an entry maps the recognizer's own words to the last thing the owner typed in their place, applied only to
// whole words, case-insensitively, longest phrase first. Nothing here guesses, and nothing leaves the Mac.
import Foundation

/// One word of a text with the punctuation that hangs on its two ends. A match compares `core`s; a replacement keeps the first word's `lead`
/// and the last word's `trail`, so "send," becomes "fm-send,".
struct DictationWord: Equatable {
    var lead: String
    var core: String
    var trail: String
    /// The whitespace after the word, kept so a text is rebuilt as it was. Whitespace before the first word is a word with no core.
    var space: String

    private static let leadMarks = Set<Character>("\"'“‘([{")
    private static let trailMarks = Set<Character>(",.;:!?)]}\"'”’…")

    var text: String { lead + core + trail }

    static func split(_ text: String) -> [DictationWord] {
        var out: [DictationWord] = []
        var chunk = ""
        var space = ""
        func flush() {
            defer { chunk = ""; space = "" }
            if chunk.isEmpty {
                if !space.isEmpty { out.append(DictationWord(lead: "", core: "", trail: "", space: space)) }
                return
            }
            var chars = Array(chunk)
            var lead = "", trail = ""
            while chars.count > 1, leadMarks.contains(chars[0]) { lead.append(chars.removeFirst()) }
            while chars.count > 1, trailMarks.contains(chars[chars.count - 1]) { trail = String(chars.removeLast()) + trail }
            if chars.allSatisfy({ leadMarks.contains($0) || trailMarks.contains($0) }) {
                // Marks only: there is no core to match on.
                out.append(DictationWord(lead: "", core: "", trail: chunk, space: space))
            } else {
                out.append(DictationWord(lead: lead, core: String(chars), trail: trail, space: space))
            }
        }
        var inSpace = false
        for ch in text {
            if ch.isWhitespace {
                inSpace = true
                space.append(ch)
            } else {
                if inSpace { flush(); inSpace = false }
                chunk.append(ch)
            }
        }
        flush()
        return out
    }
}

public struct ReplacementTable: Equatable, Sendable {
    public static let maxEntries = 500
    public static let maxPhraseWords = 3
    public static let maxReplacementWords = 4
    public static let maxReplacementLength = 80

    /// Normalized recognizer phrase (lowercase words joined by one space) to the owner's text.
    public private(set) var entries: [String: String]

    public init(entries: [String: String] = [:]) { self.entries = entries }

    public var count: Int { entries.count }

    /// What a replacement did to a text: the normalized phrase it matched and what it put there.
    public struct Applied: Equatable, Sendable {
        public var raw: String
        public var to: String
        public init(raw: String, to: String) { self.raw = raw; self.to = to }
    }

    /// The lookup key for a phrase: its words' cores, lowercased, joined by one space. nil for an empty phrase or one longer than a phrase may be.
    public static func normalize(_ phrase: String) -> String? {
        let cores = DictationWord.split(phrase).filter { !$0.text.isEmpty }.map { $0.core.lowercased() }
        guard !cores.isEmpty, !cores.contains(""), cores.count <= maxPhraseWords else { return nil }
        return cores.joined(separator: " ")
    }

    /// Remembers that the recognizer's `raw` words are to be written as `to`. False when the pair is not allowed (empty, too long, a line break, no
    /// change, or the table is full and the phrase is new).
    @discardableResult
    public mutating func learn(raw: String, to: String) -> Bool {
        let target = to.trimmingCharacters(in: .whitespaces)
        guard let key = Self.normalize(raw), !target.isEmpty, target.count <= Self.maxReplacementLength,
              !target.contains(where: { $0.isNewline }), TextDiff.words(target).count <= Self.maxReplacementWords else { return false }
        if target == raw.trimmingCharacters(in: .whitespaces) { return false }
        if entries[key] == nil, entries.count >= Self.maxEntries { return false }
        entries[key] = target
        return true
    }

    public mutating func forgetAll() { entries = [:] }

    /// The text with every whole-word match replaced, and what was replaced.
    public func apply(to text: String) -> (text: String, applied: [Applied]) {
        guard !entries.isEmpty else { return (text, []) }
        let words = DictationWord.split(text)
        var out = ""
        var applied: [Applied] = []
        var i = 0
        while i < words.count {
            var matched = false
            if !words[i].core.isEmpty {
                for len in stride(from: min(Self.maxPhraseWords, words.count - i), through: 1, by: -1) {
                    let run = Array(words[i..<(i + len)])
                    // A comma inside the phrase does not break it (the recognizer writes "leader, he seem" for a name it split); any other mark does (an end of a sentence is not inside a name).
                    if run.contains(where: { $0.core.isEmpty }) { continue }
                    if len > 1, zip(run.dropLast(), run.dropFirst()).contains(where: { !($0.0.trail.isEmpty || $0.0.trail == ",") || !$0.1.lead.isEmpty }) { continue }
                    let key = run.map { $0.core.lowercased() }.joined(separator: " ")
                    guard let to = entries[key] else { continue }
                    let last = run[len - 1]
                    out += run[0].lead + to + last.trail + last.space
                    applied.append(Applied(raw: key, to: to))
                    i += len
                    matched = true
                    break
                }
            }
            if !matched { out += words[i].text + words[i].space; i += 1 }
        }
        return (out, applied)
    }
}

extension ReplacementTable: Codable {
    private enum Keys: String, CodingKey { case entries }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let raw = try c.decode([String: String].self, forKey: .entries)
        // Whatever a hand edit or an older build left is held to the same rules as a learned pair.
        var table = ReplacementTable()
        for (k, v) in raw.sorted(by: { $0.key < $1.key }) { table.learn(raw: k, to: v) }
        self = table
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(entries, forKey: .entries)
    }
}

/// Where Conn keeps its settings: `UserDefaults` in the app (the standard domain, or the test domain of a scripted launch), a dictionary in a test.
public protocol DictationSettings: AnyObject {
    func settingData(forKey key: String) -> Data?
    func setSettingData(_ data: Data?, forKey key: String)
}

public enum ReplacementStore {
    public static let key = "conn.dictation.replacements"

    public static func load(from store: DictationSettings) -> ReplacementTable {
        guard let data = store.settingData(forKey: key), let table = try? JSONDecoder().decode(ReplacementTable.self, from: data) else { return ReplacementTable() }
        return table
    }

    public static func save(_ table: ReplacementTable, to store: DictationSettings) {
        if table.count == 0 { store.setSettingData(nil, forKey: key); return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        store.setSettingData(try? encoder.encode(table), forKey: key)
    }
}

/// Turns the owner's edit of dictated text into table entries. It reads the box's text as the dictation landed it and as it is now, finds the
/// words that were replaced inside the dictated part, and keeps only a pair that looks like a recognizer mistake over a name or a symbol: a rewording
/// ("fix" to "repair") is the owner's choice for that message, not something to apply to every later press.
public enum ReplacementLearner {
    public struct Pair: Equatable, Sendable {
        public var raw: String
        public var to: String
        public init(raw: String, to: String) { self.raw = raw; self.to = to }
    }

    static let maxRemovedWords = ReplacementTable.maxPhraseWords
    static let maxAddedWords = ReplacementTable.maxReplacementWords

    /// - landed: the whole box as it was right after the dictation landed.
    /// - final: the whole box now.
    /// - dictated: the UTF-16 range of `landed` the dictation wrote.
    /// - applied: the replacements that dictation made, so a correction of a table output maps back to the recognizer's words.
    public static func pairs(landed: String, final: String, dictated: Range<Int>, applied: [ReplacementTable.Applied]) -> [Pair] {
        let old = DictationWord.split(landed)
        let new = DictationWord.split(final)
        // Where each old word's core starts and ends, in UTF-16 units of `landed`.
        var starts: [Int] = []
        var ends: [Int] = []
        var cursor = 0
        for w in old {
            starts.append(cursor + w.lead.utf16.count)
            cursor += w.text.utf16.count
            ends.append(cursor - w.trail.utf16.count)
            cursor += w.space.utf16.count
        }
        var out: [Pair] = []
        for h in TextDiff.hunks(old: old.map(\.text), new: new.map(\.text)) {
            guard !h.old.isEmpty, !h.new.isEmpty, h.old.count <= maxRemovedWords, h.new.count <= maxAddedWords else { continue }
            guard h.old.allSatisfy({ starts[$0] >= dictated.lowerBound && ends[$0] <= dictated.upperBound }) else { continue }
            let removed = Array(old[h.old]), added = Array(new[h.new])
            guard !removed.contains(where: { $0.core.isEmpty }), !added.contains(where: { $0.core.isEmpty }) else { continue }
            let rawText = removed.map(\.core).joined(separator: " ")
            // The added words as typed, without the marks that hang on the two ends (the table keeps the text's own).
            var parts = added.map(\.text)
            parts[0] = added.count == 1 ? added[0].core : added[0].core + added[0].trail
            if added.count > 1 { parts[parts.count - 1] = added[added.count - 1].lead + added[added.count - 1].core }
            let to = parts.joined(separator: " ")
            guard let key = ReplacementTable.normalize(rawText) else { continue }
            // A correction of what the table put there is a correction of the table's own entry.
            let own = applied.first(where: { ReplacementTable.normalize($0.to) == key })
            let rawKey = own?.raw ?? key
            // Correcting what the table itself wrote is the table's own self-correction (the owner already trusted that entry), so it needs no further test.
            guard own != nil || looksLikeAMistake(raw: rawKey, to: to) else { continue }
            let pair = Pair(raw: rawKey, to: to)
            if !out.contains(pair) { out.append(pair) }
        }
        return out
    }

    /// A recognizer mistake over a name or a symbol, and not the owner's rewording: the heard letters must be near the written ones. A one-off edit that merely contains a dash, a dot
    /// or a digit ("the tests" to "pytest.ini", "main" to "release/2.1", "to" to "to-do") is a different text, not a mistake, and would rewrite every later dictation of those words
    /// (the code review of this change). Near means: only the case or the formatting changed ("fm send" to "fm-send", "readme.md" to "README.md"), or the edit is a name or a symbol and
    /// at most 40 % of the letters differ ("leader he seem" to "leader-seam"), or the recognizer split or joined a name ("hurt her" to "Herdr") and at most 60 % differ.
    static func looksLikeAMistake(raw: String, to: String) -> Bool {
        let letters: (String) -> String = { String($0.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let a = letters(raw), b = letters(to)
        // Numbers only: a fact of that message, not a mistake to repeat.
        guard a.contains(where: { $0.isLetter }) || b.contains(where: { $0.isLetter }) else { return false }
        if raw == to { return false }
        // A change of case alone: only an inner capital ("readme.md" to "README.md", "github" to "GitHub") is a name; a capital first letter is the sentence's.
        if raw.lowercased() == to.lowercased() { return to.dropFirst().contains(where: { $0.isUppercase }) }
        // Formatting only: "fm send" to "fm-send".
        if a == b { return true }
        let longest = max(a.count, b.count)
        guard longest > 0 else { return false }
        let ratio = Double(editDistance(Array(a), Array(b))) / Double(longest)
        let tokenMarks = Set<Character>("-_./:@#")
        if to.contains(where: { tokenMarks.contains($0) || $0.isNumber }) || to.dropFirst().contains(where: { $0.isUppercase }) { return ratio <= 0.4 }
        // The recognizer split or joined a name: the word counts differ. A swap of one plain word for another that spells near it ("fix" for "fixed") is the owner's wording.
        return TextDiff.words(raw).count != TextDiff.words(to).count && ratio <= 0.6
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
