// How much of a long reply, agent message or message of yours shows before its "Show …" line, as the reader page's `.clip`
// (`prototype/template.html`): 13.5 em of its text, the last 2.5 em fading (your message does not fade). The text maker keeps a folded
// text whole and marks its runs (`Deco.clip`); where the height falls depends on the column's width, so the cut is made when the turn
// goes into the text view (`TurnText.clipped`). Pure: any thread. macOS and iOS.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum Clip {
    static let limitWords = 90
    /// Your own message is clipped later than a reply (`inputBlock` on the page).
    static let messageLimit = 120
    static let heightEm: CGFloat = 13.5
    static let fadeEm: CGFloat = 2.5
    /// The column a text is cut for before any view has a width (a check without a window, a test).
    static let width: CGFloat = 600

    static func words(_ s: String) -> Int { s.split(whereSeparator: \.isWhitespace).count }
}

/// What a run of cuts shares: the attributes a style is laid out with, each made once, and the memory of text layouts (below). A layout is
/// the expensive part of a cut. A pass belongs to one thread (the display's assembly, or one chunk of turns of the fold find): it is not
/// safe from two, but its memory is. Its answers are the same as a cut made with no memory at all.
final class ClipPass {
    let attributes: AttributeCache
    fileprivate let memory: ClipMemory?
    /// How many folded texts this pass has cut, how many of them its memory answered, and how many text layouts it made: a text its memory
    /// knows is not laid out again.
    private(set) var cuts = 0
    private(set) var hits = 0
    private(set) var layouts = 0
    /// How many tables this pass has measured: a table its memory knows is not measured again.
    private(set) var tableMeasures = 0

    /// `memory` nil makes every layout again (a measurement of the cut itself).
    init(attributes: AttributeCache = AttributeCache(), memory: ClipMemory? = .shared) {
        self.attributes = attributes
        self.memory = memory
    }

    fileprivate func cutStarted() { cuts += 1 }
    fileprivate func remembered() { hits += 1 }
    fileprivate func laidOut() { layouts += 1 }

    /// What a table's rows measure drawn `key.fill` wide (0: as its words alone size it).
    fileprivate func size(of whole: TableModel, key: TableKey) -> TableSize {
        if let known = memory?.size(key) { return known }
        // Measured on a copy: this may be off the main thread, and the table's own layout belongs to the views on it.
        let copy = TableModel(allRows: whole.rows, align: whole.align)
        let drawnAs = copy.stretched(to: key.fill)
        let size = TableSize(widths: copy.layout.widths, heights: drawnAs.heights, height: drawnAs.size.height)
        tableMeasures += 1
        memory?.keep(size, as: key)
        return size
    }
}

/// Words by their exact UTF-16 units, as a layout's offsets count them. A Swift `String` is equal to a canonically equivalent one (U+212B and
/// U+00C5), which is not the same input to a layout.
fileprivate struct Units: Hashable {
    var units: [UInt16]
    init(_ s: String) { units = Array(s.utf16) }
    func hash(into hasher: inout Hasher) { units.withUnsafeBytes { hasher.combine(bytes: $0) } }
}

/// What decides a table's size in a cut: its words (a table's mirror holds every cell's), its columns, and how wide it is drawn.
fileprivate struct TableKey: Hashable {
    var text: Units
    var columns: Int
    var fill: CGFloat
}

/// The columns' widths, the rows' heights and the whole height of a table as it is drawn.
fileprivate struct TableSize {
    var widths: [CGFloat]
    var heights: [CGFloat]
    var height: CGFloat
}

/// What decides where a folded text is cut: its words, each run's style and decoration, the table a run draws (by its words and the width it
/// is drawn at, which the table style and the column decide), the column and the type size the height is counted in. Two texts with the same
/// key are laid out the same, whoever asks and whenever.
fileprivate struct CutKey: Hashable {
    struct Piece: Hashable { var length: Int32; var style: StyleKey; var deco: Deco; var table: TableKey? }
    var width: CGFloat
    var em: CGFloat
    var text: Units
    var pieces: [Piece]

    /// About how much memory the key and its answer hold.
    var cost: Int { 256 + text.units.count * 2 + pieces.reduce(0) { $0 + 160 + ($1.table?.text.units.count ?? 0) * 2 } }
}

/// What the layout of a folded text answered the cut: the end of the last line that fits, and the bottom of each line the cut asked about.
/// Never changed once it is kept.
fileprivate struct CutLayout {
    var keep: Int
    var bottoms: [Int: CGFloat]
}

/// The layouts of folded texts, by what decides them (`CutKey`), and the sizes of their tables (`TableKey`). The display cuts every folded text of
/// a conversation when it assembles it, and the find bar cuts the same texts again to work out the words they hide, in the same column: the
/// second time is a lookup. Content-addressed, so a hit is the answer the layout would give. Bounded by an estimate of what it holds, in two
/// generations: when the young one is full the old one is dropped and the young becomes old, and what the old one answers moves to the young.
/// A conversation whose texts are more than the bound is therefore laid out again by the second cut that reads them in the same order (it
/// costs what a cut with no memory costs). Safe from any thread.
final class ClipMemory: @unchecked Sendable {
    /// One for the reader: a text is the same text in whichever conversation or column it sits. The reader empties it when it shows another
    /// conversation.
    static let shared = ClipMemory()

    private struct Generation {
        var layouts: [CutKey: CutLayout] = [:]
        var tableSizes: [TableKey: TableSize] = [:]
        var bytes = 0
    }

    private let lock = NSLock()
    private var young = Generation()
    private var old = Generation()
    private var asked = 0, answered = 0
    private let half: Int

    /// 48 MB holds the folded texts of a conversation of about eight thousand turns (the estimate counts what a key holds with some room),
    /// so that the find bar, which comes after the display, finds all of them.
    init(limit: Int = 48 << 20) { half = limit / 2 }

    /// How many layouts it holds.
    var count: Int { lock.lock(); defer { lock.unlock() }; return young.layouts.count + old.layouts.count }
    /// How many layouts it was asked for, and how many it had.
    var lookups: (asked: Int, answered: Int) { lock.lock(); defer { lock.unlock() }; return (asked, answered) }

    /// Lets everything go.
    func clear() { lock.lock(); defer { lock.unlock() }; young = Generation(); old = Generation() }

    fileprivate func layout(_ key: CutKey) -> CutLayout? {
        lock.lock(); defer { lock.unlock() }
        asked += 1
        if let l = young.layouts[key] { answered += 1; return l }
        guard let l = old.layouts[key] else { return nil }
        answered += 1
        admit(cost: key.cost + l.bottoms.count * 24)
        young.layouts[key] = l
        return l
    }

    fileprivate func size(_ key: TableKey) -> TableSize? {
        lock.lock(); defer { lock.unlock() }
        if let s = young.tableSizes[key] { return s }
        guard let s = old.tableSizes[key] else { return nil }
        admit(cost: Self.cost(key, s))
        young.tableSizes[key] = s
        return s
    }

    fileprivate func keep(_ layout: CutLayout, as key: CutKey) {
        lock.lock(); defer { lock.unlock() }
        guard young.layouts[key] == nil else { return }
        admit(cost: key.cost + layout.bottoms.count * 24)
        young.layouts[key] = layout
    }

    fileprivate func keep(_ size: TableSize, as key: TableKey) {
        lock.lock(); defer { lock.unlock() }
        guard young.tableSizes[key] == nil else { return }
        admit(cost: Self.cost(key, size))
        young.tableSizes[key] = size
    }

    private static func cost(_ key: TableKey, _ size: TableSize) -> Int { 256 + key.text.units.count * 2 + (size.widths.count + size.heights.count) * 8 }

    /// Counts `cost` into the young generation, which becomes the old one when it is full. Called with the lock held.
    private func admit(cost: Int) {
        if young.bytes + cost > half { old = young; young = Generation() }
        young.bytes += cost
    }
}

extension TurnText {
    /// This turn as a text container `width` wide shows it: every folded text cut at the clip's height.
    func clipped(width: CGFloat, pass: ClipPass = ClipPass()) -> TurnText {
        guard runs.contains(where: { $0.deco.contains(.clip) }) else { return self }
        var out = self
        out.text = ""; out.length = 0; out.runs = []
        let ns = text as NSString
        var i = 0, at = 0
        while i < runs.count {
            guard runs[i].deco.contains(.clip) else {
                out.append(runs[i], ns.substring(with: NSRange(location: at, length: Int(runs[i].length))))
                at += Int(runs[i].length); i += 1
                continue
            }
            var j = i, end = at
            while j < runs.count, runs[j].deco.contains(.clip) { end += Int(runs[j].length); j += 1 }
            // The fold's own line follows: its key says whose text this is.
            var key = ""
            if j < runs.count, runs[j].link >= 0, let url = URL(string: links[Int(runs[j].link)]), case .toggle(let k)? = ReaderAction(url) { key = k }
            // A layout and a table's measure leave a good deal of autoreleased text objects behind. A cut is the unit they are let go in: off the
            // main thread (the display's assembly, the find bar's build) nothing else drains the pool until the whole run is done, and thousands of
            // cuts held tens of gigabytes and made every one that followed slower.
            autoreleasepool {
                cut(Array(runs[i..<j]), ns.substring(with: NSRange(location: at, length: end - at)), key: key, width: width, pass: pass, into: &out)
            }
            i = j; at = end
        }
        return out
    }

    private mutating func append(_ run: Run, _ s: String) {
        var r = run
        r.length = Int32(s.utf16.count)
        guard r.length > 0 else { return }
        runs.append(r)
        text += s
        length += Int(r.length)
    }

    /// The runs of one folded text, cut to the clip's height, put at the end of `out`.
    private func cut(_ part: [Run], _ s: String, key: String, width: CGFloat, pass: ClipPass, into out: inout TurnText) {
        pass.cutStarted()
        let ns = s as NSString
        let em = CGFloat(key.hasPrefix("note:") ? PageTokens.Size.agentMessage : TurnTextMaker.body.size)
        let limit = Clip.heightEm * em
        var starts: [Int] = []
        var at = 0
        for r in part { starts.append(at); at += Int(r.length) }
        func run(at offset: Int) -> Int { max(0, (starts.firstIndex { $0 > offset } ?? part.count) - 1) }

        // Each table's size, drawn as wide as the column lets it be. Kept by the table's words, so a table the display measured is not measured
        // again for the find bar's cut: a table is sized by the column and the table style, which are in the key with it.
        var measured: [Int: TableSize] = [:]
        var pieces: [CutKey.Piece] = []
        for (n, r) in part.enumerated() {
            var table: TableKey? = nil
            if r.table >= 0 {
                let a = pass.attributes.attrs(styles[Int(r.style)], deco: r.deco)
                let room = max(60, ContentLook.room(width, padding: PageTokens.linePadding, paragraph: a[.paragraphStyle] as? NSParagraphStyle) - 4)
                let whole = tables[Int(r.table)]
                let k = TableKey(text: Units(whole.mirror.text), columns: whole.columns, fill: TablePool.style == .grid ? room : 0)
                measured[n] = pass.size(of: whole, key: k)
                table = k
            }
            pieces.append(.init(length: r.length, style: styles[Int(r.style)], deco: r.deco, table: table))
        }

        // What the layout answers is kept by what decides it.
        let memoKey: CutKey? = pass.memory == nil ? nil : CutKey(width: width, em: em, text: Units(s), pieces: pieces)
        let known = memoKey.flatMap { pass.memory?.layout($0) }
        if known != nil { pass.remembered() }
        var bottoms = known?.bottoms ?? [:]

        // The text as the view draws it, a table as a line of its height, laid out in a container as tall as the clip. The height is the line's,
        // not an attachment's: the Mac's older layout manager did not size an attachment by its `bounds`, and no table was cut. Made when the
        // first answer is needed, which is never for a text this pass has laid out before.
        var laid: (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer)? = nil
        func manager() -> NSLayoutManager {
            if let l = laid { return l.manager }
            let drawn = NSMutableAttributedString(string: s)
            for (n, r) in part.enumerated() {
                var a = pass.attributes.attrs(styles[Int(r.style)], deco: r.deco)
                if let size = measured[n] {
                    let line = (a[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                    line.minimumLineHeight = size.height
                    line.maximumLineHeight = size.height
                    line.lineSpacing = 0
                    a[.paragraphStyle] = line
                }
                drawn.setAttributes(a, range: NSRange(location: starts[n], length: Int(r.length)))
            }
            let storage = NSTextStorage(attributedString: drawn)
            let made = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: width, height: limit))
            container.lineFragmentPadding = PageTokens.linePadding   // as the view's, so lines wrap where they do there
            made.addTextContainer(container)
            storage.addLayoutManager(made)
            pass.laidOut()
            laid = (storage, made, container)
            return made
        }
        // The layout manager does not keep its text storage alive.
        defer { withExtendedLifetime(laid?.storage) {} }

        var keep: Int
        if let known {
            keep = known.keep
        } else {
            let m = manager()
            let glyphs = m.glyphRange(for: laid!.container)
            keep = NSMaxRange(m.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        // What the layout answered is kept when the cut ends, with every line the cut asked about.
        let answered = keep
        defer { if known == nil, let key = memoKey { pass.memory?.keep(CutLayout(keep: answered, bottoms: bottoms), as: key) } }

        /// The bottom of the line that holds a character; `short` is the foot of a table that did not fit, which the container has not laid out.
        var short: (at: Int, foot: CGFloat)? = nil
        func bottom(_ offset: Int) -> CGFloat {
            if let s = short, offset >= s.at { return s.foot }
            if let b = bottoms[offset] { return b }
            let m = manager()
            let b = m.lineFragmentUsedRect(forGlyphAt: m.glyphIndexForCharacter(at: offset), effectiveRange: nil).maxY
            bottoms[offset] = b
            return b
        }

        // A table whose rows reach past the height is cut there. Its foot is counted from its own rows, not read from the layout manager, which
        // gave no cut for a reply that is only a table.
        for n in measured.keys.sorted() where starts[n] <= keep {
            let top = starts[n] > 0 ? bottom(starts[n] - 1) : 0
            if top + (measured[n]?.heights.reduce(0, +) ?? 0) > limit { keep = starts[n]; break }
        }

        // A table the height falls in keeps its header and the rows that fit; the others are hidden words (`FoldText`).
        var shortTable: (run: Int, table: TableModel)? = nil
        if keep < ns.length, let sizes = measured[run(at: keep)] {
            let n = run(at: keep)
            let whole = tables[Int(part[n].table)]
            let top = keep > 0 ? bottom(keep - 1) : 0
            var height: CGFloat = 0, rows = 0
            for h in sizes.heights { if top + height + h > limit { break }; height += h; rows += 1 }
            if rows > 0 || keep == 0 {
                shortTable = (n, TableModel(allRows: Array(whole.rows.prefix(max(1, rows))), align: whole.align, widths: sizes.widths))
                short = (starts[n], top + height)
                keep = starts[n] + 1
            }
        }
        // A code box is never cut down to its Copy line.
        if keep < ns.length, keep > 0, part[run(at: keep - 1)].deco.contains(.codeHead) {
            keep = ns.paragraphRange(for: NSRange(location: keep - 1, length: 0)).location
        }
        let isCut = keep < ns.length
        // The blank end of the last line kept goes; a line end is put back below.
        var end = keep
        while end > 0, let c = UnicodeScalar(ns.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(c) { end -= 1 }
        if !isCut { end = ns.length }

        // The last 2.5 em of what shows fades: each paragraph that reaches into them, and how far its foot is above the end.
        let fades = key != "message"
        var last = end
        while last > 0, ns.character(at: last - 1) == 0x0A { last -= 1 }
        let foot = last > 0 ? bottom(last - 1) : 0

        var first = 0
        while first < end {
            let paragraph = ns.paragraphRange(for: NSRange(location: first, length: 0))
            let stop = min(NSMaxRange(paragraph), end)
            var words = stop
            while words > first, ns.character(at: words - 1) == 0x0A { words -= 1 }
            let below = words > first ? foot - bottom(words - 1) : 0
            let faded = fades && words > first && below < Clip.fadeEm * em
            for (n, r) in part.enumerated() {
                let a = max(starts[n], first), b = min(starts[n] + Int(r.length), stop)
                guard b > a else { continue }
                var piece = r
                if faded { piece.deco.insert(.fade); piece.below = Float(max(0, below)); piece.fade = Float(Clip.fadeEm * em) }
                if let t = shortTable, t.run == n { piece.table = Int32(out.tables.count); out.tables.append(t.table) }
                out.append(piece, ns.substring(with: NSRange(location: a, length: b - a)))
            }
            first = stop
        }
        guard isCut, end > 0, ns.character(at: end - 1) != 0x0A else { return }
        let n = run(at: end - 1)
        var newline = out.runs[out.runs.count - 1]
        newline.table = -1
        newline.link = -1
        if newline.deco.contains(.quote) { newline.deco.insert(.last) }
        // Copy on a cut code box still copies all of its code, which travels with the box's last line end.
        if styles[Int(part[n].style)].box, !part[n].deco.contains(.codeHead) {
            var code = ns.substring(with: ns.paragraphRange(for: NSRange(location: end - 1, length: 0)))
            if code.hasSuffix("\n") { code.removeLast() }
            newline.link = Int32(out.links.count)
            out.links.append(code.replacingOccurrences(of: "\u{2028}", with: "\n"))
            newline.deco.insert(.wholeCode)
        }
        out.append(newline, "\n")
    }
}
