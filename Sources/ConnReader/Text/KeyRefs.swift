// Keys a reply names, linked to the reply that asked them: a port of the reader page's `prototype/keyrefs.js` (its tests are
// `setup/transcript-reader/keyrefs.test.js`). The reader's build gives a reply that names a key an earlier reply asked as a keyed card
// `key_links` (`Turn.keyLinks`): { "E1": <id of the reply that asked it> }, the most recent such reply before this one. Each word of the
// reply's prose that is one of those keys is a link to that reply: `E1`, `E1=a`, `E1-E3` (the key at each end), `E1, E2`. A key that is not
// in the map, a word that only looks like one (H2O, A4 in "A4 paper" when nothing asked A4), a code span and a code block stay text: no
// link that goes nowhere. Where a key is looked for (prose only, after the file paths) is the text maker's (`TurnText+C5.swift`).
// Foundation only: macOS and iOS.
import Foundation

enum KeyRefs {
    struct Found: Equatable { var start: Int; var end: Int; var key: String; var uid: String }

    /// A capital letter and one or two digits, not followed by more of a word.
    private static let key = try! NSRegularExpression(pattern: #"[A-Z][0-9]{1,2}(?![A-Za-z0-9_])"#)

    private static func isWord(_ u: UInt16) -> Bool {
        (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
    }

    /// The keys in `text` that have a link, by UTF-16 offsets. A key at the end of a longer word (`HR2`, `v2`) is not a key of its own.
    static func scan(_ text: String, _ links: [String: String]) -> [Found] {
        guard !links.isEmpty, !text.isEmpty else { return [] }
        let ns = text as NSString
        var out: [Found] = []
        for m in key.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > 0, isWord(ns.character(at: m.range.location - 1)) { continue }
            let k = ns.substring(with: m.range)
            if let uid = links[k], !uid.isEmpty { out.append(Found(start: m.range.location, end: m.range.location + m.range.length, key: k, uid: uid)) }
        }
        return out
    }
}
