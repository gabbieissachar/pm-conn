// Session references as links in the text view's storage (slice C5). The rules of what names a session are `SessionRefs.swift`; this puts the
// links in, takes them out, and keeps, per turn, what a later change of the conversation list needs to know. A link is decided when text is put in
// the view, never when it is built: the list of conversations changes while a conversation is open, and the build cache holds no link of this kind.
//
// Only the runs the text maker marked `refs` (a reply's plain words and inline code spans) are read. A turn keeps those runs (where they are in
// the turn, whether one is a code span, the colour it was built with) and the words in them that could name a session whatever the index
// says. A new index touches a turn only when one of its words resolves differently, and the kept runs let the turn's links be taken out
// exactly (the link off, the run's own colour back) and put in again. Foundation only: macOS and iOS.
import Foundation
#if os(macOS)
import AppKit
#endif

/// A run of a turn whose words may name a session: its place in the turn, in UTF-16 units.
struct RefRun: Equatable, Sendable {
    var offset: Int
    var length: Int
    /// An inline code span: linked only when all of it is the reference.
    var code: Bool
    /// The colour the run was built with, put back when its link goes.
    var color: ColorKey
}

struct TurnRefs: Equatable, Sendable {
    var runs: [RefRun]
    /// The distinct words in the runs that could name a session (label-shaped, an id, or the start of an id after "session"), sorted; a word
    /// read where the start of an id counts, and a whole code span, carry a leading "~".
    var names: [String] = []
}

enum SessionLinks {
    /// The turn action a link to another session carries: `conn-reader:turn?a=session&v=<conversation id>`.
    static let action = "session"

    /// Takes every session link out of a turn's `refs` runs: the link attribute off, and the run's own colour back.
    static func clear(_ storage: NSMutableAttributedString, turnStart: Int, runs: [RefRun]) {
        for run in runs {
            let r = NSRange(location: turnStart + run.offset, length: run.length)
            storage.removeAttribute(.link, range: r)
            #if os(macOS)
            storage.removeAttribute(.toolTip, range: r)
            #endif
            storage.addAttribute(.foregroundColor, value: Styles.color(run.color), range: r)
        }
    }

    /// Reads a turn's `refs` runs and puts in the links the index resolves (the page's purple, as its `a.session-ref`). Returns the
    /// turn's words. The caller holds the storage in `beginEditing`.
    @discardableResult
    static func decorate(_ storage: NSMutableAttributedString, turnStart: Int, runs: [RefRun], index: SessionRefs.Index) -> [String] {
        guard let first = runs.first, let last = runs.last else { return [] }
        let lo = turnStart + first.offset, hi = turnStart + last.offset + last.length
        guard hi > lo else { return [] }
        var all = [UInt16](repeating: 0, count: hi - lo)
        (storage.string as NSString).getCharacters(&all, range: NSRange(location: lo, length: hi - lo))
        var names = Set<String>()
        var hits: [(range: NSRange, to: SessionRefs.Target)] = []
        for run in runs where run.length > 0 {
            let a = run.offset - first.offset
            let part = Array(all[a..<(a + run.length)])
            if run.code {
                let text = String(decoding: part, as: UTF16.self)
                if let n = SessionRefs.wholeName(text) { names.insert(n) }
                if index.any, let t = SessionRefs.wholeTarget(text, index) { hits.append((NSRange(location: turnStart + run.offset, length: run.length), t)) }
            } else {
                SessionRefs.words(in: part) { s, e, token, prefix in
                    names.insert(prefix ? "~" + token : token)
                    if index.any, let t = SessionRefs.resolve(token, index, prefix: prefix) { hits.append((NSRange(location: turnStart + run.offset + s, length: e - s), t)) }
                }
            }
        }
        // A link is only made for what a click can read back (`ReaderAction.validTurnArg`).
        for hit in hits where ReaderAction.validTurnArg(hit.to.id) {
            guard let url = URL(string: ReaderAction.turn(action, hit.to.id).link) else { continue }
            storage.addAttributes([.link: url, .foregroundColor: Styles.color(.mate)], range: hit.range)
            #if os(macOS)
            storage.addAttribute(.toolTip, value: LinkTips.session(hit.to.name), range: hit.range)
            #endif
        }
        return names.sorted()
    }

    /// Whether a turn's words resolve differently under a new index: only then is the turn edited. `memo` keeps each word's answer for the whole pass over
    /// the turns (the same word is in many of them).
    static func affected(_ names: [String], old: SessionRefs.Index, new: SessionRefs.Index, memo: inout [String: Bool]) -> Bool {
        for name in names {
            if let known = memo[name] { if known { return true }; continue }
            let was = SessionRefs.target(name: name, old), now = SessionRefs.target(name: name, new)
            let differs = was?.id != now?.id || was?.name != now?.name
            memo[name] = differs
            if differs { return true }
        }
        return false
    }

    static func affected(_ names: [String], old: SessionRefs.Index, new: SessionRefs.Index) -> Bool {
        var memo: [String: Bool] = [:]
        return affected(names, old: old, new: new, memo: &memo)
    }
}
