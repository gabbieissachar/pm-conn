// Turns built turns (TurnText) into the text view's storage: the characters of every turn, then one attribute set per run,
// a table's run getting its attachment. Runs on any thread: nothing here touches a view. Appends make the same for one turn.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One attribute dictionary per distinct style, made once.
final class AttributeCache {
    private var byStyle: [StyleKey: [NSAttributedString.Key: Any]] = [:]
    private var byLook: [Look: [NSAttributedString.Key: Any]] = [:]
    private struct Look: Hashable { var style: StyleKey; var deco: Deco }

    func attrs(_ k: StyleKey) -> [NSAttributedString.Key: Any] {
        if let a = byStyle[k] { return a }
        let a = Styles.attributes(k)
        byStyle[k] = a
        return a
    }

    /// A style's attributes with what a decoration adds to them (`ContentLook.apply`, for a run with no words of its own for the drawing): what
    /// a folded text is laid out with when it is cut.
    func attrs(_ k: StyleKey, deco: Deco) -> [NSAttributedString.Key: Any] {
        if deco.isEmpty { return attrs(k) }
        let look = Look(style: k, deco: deco)
        if let a = byLook[look] { return a }
        var a = attrs(k)
        ContentLook.apply(deco, note: nil, to: &a)
        byLook[look] = a
        return a
    }
    var count: Int { byStyle.count }
}

struct Assembled {
    let text: NSTextStorage
    /// Where each turn starts in the text (UTF-16 offsets), and the tables.
    var starts: [Int]
    let mirror: Mirror
    var runs = 0
    /// Slice C5: each turn's words that may name a session, by turn id (only turns that have some), and the index the links in `text` were made with.
    var refs: [String: TurnRefs] = [:]
    var sessions: SessionRefs.Index = .empty
    /// The width the folded texts were cut for.
    var width: CGFloat = Clip.width
}

enum Assembler {
    /// Appends turns to `out` (empty or holding earlier turns), recording turn starts and tables.
    static func append(_ turns: [TurnText], to out: NSMutableAttributedString, starts: inout [Int], mirror: Mirror, cache: AttributeCache) -> Int {
        var refs: [String: TurnRefs] = [:]
        return append(turns, to: out, starts: &starts, mirror: mirror, cache: cache, sessions: .empty, refs: &refs)
    }

    /// The same with the links to other sessions that `sessions` resolves in each turn's reply (slice C5), and, in `refs`, what each turn keeps of
    /// them: where its words are and which of them could name a session, so that a later index can change the links in place.
    static func append(_ turns: [TurnText], to out: NSMutableAttributedString, starts: inout [Int], mirror: Mirror, cache: AttributeCache,
                       sessions: SessionRefs.Index, refs: inout [String: TurnRefs], width: CGFloat = Clip.width) -> Int {
        // The same attributes the text is made with lay the folded texts out, and each layout is kept for the find bar's second cut of the text.
        let pass = ClipPass(attributes: cache)
        let turns = turns.map { $0.clipped(width: width, pass: pass) }
        let base = out.length
        let chars = out.mutableString
        for t in turns { chars.append(t.text) }
        var at = base
        var runs = 0
        out.beginEditing()
        for t in turns {
            starts.append(at)
            let turnStart = at
            var refRuns: [RefRun] = []
            var gaps: [(offset: Int, gap: RowGap)] = []
            let attrs = t.styles.map { cache.attrs($0) }
            for r in t.runs {
                let range = NSRange(location: at, length: Int(r.length))
                if r.link < 0 && r.table < 0 && r.deco.isEmpty {
                    out.setAttributes(attrs[Int(r.style)], range: range)
                } else {
                    var a = attrs[Int(r.style)]
                    // A `note` run's entry in the links is words for the drawing, never a link; nor is a cut box's code.
                    let note = r.deco.contains(.note) && r.link >= 0 ? t.links[Int(r.link)] : nil
                    if !r.deco.isEmpty { ContentLook.apply(r.deco, note: note, to: &a) }
                    if r.deco.contains(.fade) { a[ContentLook.belowKey] = r.below; a[ContentLook.fadeKey] = r.fade }
                    if r.deco.contains(.wholeCode), r.link >= 0 { a[ContentLook.codeKey] = t.links[Int(r.link)] }
                    if r.link >= 0, t.links[Int(r.link)].hasPrefix(TurnText.tipPrefix) {
                        // Not a link: the words of a tooltip (a wake-up line's whole label, a doorbell's time). The phone has no tooltips.
                        #if os(macOS)
                        a[.toolTip] = String(t.links[Int(r.link)].dropFirst(TurnText.tipPrefix.count))
                        #endif
                    } else if note == nil, !r.deco.contains(.wholeCode), r.link >= 0, let url = URL(string: t.links[Int(r.link)]) {
                        // The phone has no Editor: a file path and a file chip stay plain text there.
                        #if os(iOS)
                        if let action = ReaderAction(url), action.needsEditor {} else { a[.link] = url }
                        #else
                        a[.link] = url
                        if case .turn(let name, let arg)? = ReaderAction(url) {
                            if name == "key" { a[.toolTip] = LinkTips.key(chars.substring(with: range)) }
                            if name == SheetFix.action { a[.toolTip] = SheetFix.tip(hasSheet: arg == "has") }
                        }
                        // Q11: what a permission card's button does, under the pointer.
                        if case .turn(let name, _)? = ReaderAction(url), let help = PermissionRules.help(name) { a[.toolTip] = help }
                        #endif
                    }
                    if r.table >= 0 {
                        let table = t.tables[Int(r.table)]
                        let attachment = TableAttachment(table: table, quoted: r.deco.contains(.quote), fade: r.deco.contains(.fade) ? CGFloat(r.fade - r.below) : 0, fadeEnd: r.deco.contains(.fade) ? CGFloat(r.below / r.fade) : 0)
                        a[.attachment] = attachment
                        mirror.add(offset: at, table: table, attachment: attachment)
                    }
                    if r.deco.contains(.gap) {
                        let gap = RowGap(data: nil, ofType: nil)
                        a[.attachment] = gap
                        gaps.append((at, gap))
                    }
                    out.setAttributes(a, range: range)
                }
                let style = t.styles[Int(r.style)]
                if style.refs, r.link < 0, r.table < 0 { refRuns.append(RefRun(offset: at - turnStart, length: Int(r.length), code: style.codeBack, color: style.color)) }
                at += Int(r.length)
                runs += 1
            }
            for g in gaps { g.gap.measure(out, at: g.offset) }
            if !refRuns.isEmpty {
                var kept = TurnRefs(runs: refRuns)
                kept.names = SessionLinks.decorate(out, turnStart: turnStart, runs: refRuns, index: sessions)
                refs[t.uid] = kept
            }
        }
        out.endEditing()
        mirror.storageLength = out.length
        return runs
    }

    /// The text starts with a paragraph of nothing, one point high: TextKit 2 drops the spacing before the document's first paragraph, which would cut off the first
    /// bubble's margin and padding (slice Q3). The mirror knows it is there (`Mirror.leading`), so a copy leaves it out.
    static let spacer = StyleKey(font: FontKey(size: 1), para: ParaKey(before: 0, after: 0))

    static func assemble(_ turns: [TurnText], cache: AttributeCache = AttributeCache(), sessions: SessionRefs.Index = .empty, width: CGFloat = Clip.width) -> Assembled {
        let out = NSTextStorage()
        out.mutableString.append("\n")
        out.setAttributes(cache.attrs(spacer), range: NSRange(location: 0, length: 1))
        var starts: [Int] = []
        starts.reserveCapacity(turns.count)
        let mirror = Mirror()
        mirror.leading = 1
        var refs: [String: TurnRefs] = [:]
        let runs = append(turns, to: out, starts: &starts, mirror: mirror, cache: cache, sessions: sessions, refs: &refs, width: width)
        return Assembled(text: out, starts: starts, mirror: mirror, runs: runs, refs: refs, sessions: sessions, width: width)
    }

    /// One turn on its own, for an append to a live view: its text, and its tables at offsets within it.
    static func piece(_ t: TurnText, cache: AttributeCache, sessions: SessionRefs.Index = .empty, width: CGFloat = Clip.width) -> (text: NSAttributedString, tables: [(offset: Int, table: TableModel, attachment: TableAttachment)], refs: TurnRefs?) {
        let out = NSMutableAttributedString()
        var starts: [Int] = []
        let m = Mirror()
        var refs: [String: TurnRefs] = [:]
        _ = append([t], to: out, starts: &starts, mirror: m, cache: cache, sessions: sessions, refs: &refs, width: width)
        var tables: [(Int, TableModel, TableAttachment)] = []
        for i in 0..<m.count { tables.append((m.offsets[i], m.tables[i], m.attachments[i] as! TableAttachment)) }
        return (out, tables, refs[t.uid])
    }
}
