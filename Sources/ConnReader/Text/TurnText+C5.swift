// What slice C5 adds to the text maker (an extension of `TurnTextMaker`, as the slice map asks): a reply's plain words are where a key an earlier
// reply asked becomes a link to that reply, and where a word that may name another session is marked for `SessionLinks` to read when the text
// is put in the view. The rules are `KeyRefs.swift` and `SessionRefs.swift`. Foundation only: macOS and iOS.
import Foundation

extension TurnTextMaker {
    /// The keys of a turn's reply that become links: each with the id of the turn that asked it, kept only when a click can read that id back
    /// (`ReaderAction.validTurnArg`) and it is not this turn (the reply that asks a key links nothing).
    static func keyLinks(of t: Turn) -> [String: String] {
        t.keyLinks.isEmpty ? [:] : t.keyLinks.filter { ReaderAction.validTurnArg($0.value) && $0.value != t.uid }
    }

    /// Plain words. In a reply, each key the turn's `key_links` holds is a link of the reader's own (`ReaderAction.turn("key", uid)`: the model goes to
    /// that turn) and the words between are marked `refs`; anywhere else the words are added as they are. The caller has carved out any file path, so a
    /// word is never linked twice.
    static func prose(_ text: String, _ style: StyleKey, into b: inout TurnTextBuilder) {
        guard b.reply else { b.add(text, style); return }
        var plain = style
        plain.refs = true
        let found = KeyRefs.scan(text, b.keyLinks)
        guard !found.isEmpty else { b.add(text, plain); return }
        var link = style
        link.color = .accent
        let ns = text as NSString
        var at = 0
        for k in found {
            if k.start > at { b.add(ns.substring(with: NSRange(location: at, length: k.start - at)), plain) }
            b.add(k.key, link, link: ReaderAction.turn("key", k.uid).link)
            at = k.end
        }
        if at < ns.length { b.add(ns.substring(from: at), plain) }
    }
}
