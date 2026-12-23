// The conversation as find and copy see it: the text view's characters with each table's attachment character replaced by
// that table's words (TableModel.swift, `mirror`), and, while the find bar is on, the words each closed fold hides put in where the fold's
// text would be (FoldText.swift, slice F1). The text view's storage stays as drawn; this keeps where each table sits and where each hidden
// text goes, maps offsets both ways, searches, and makes the text a copy writes. Foundation only: macOS and iOS.
//
// Two layers. The table layer is the first one built and the one tests read (`offsets`, `tables`, `starts`: mirror offsets as if there were no
// hidden text). The hidden layer sits on it: a hidden text is zero characters in the storage and `text.length` in the mirror, inserted before
// the storage character at its offset, so mirror offset = table-layer offset + the hidden text inserted at or before the character.
import Foundation

final class Mirror {
    /// The words a closed fold hides, inserted before the storage character at `offset`. `segment.text` is moved into `text` (kept once).
    struct Hidden {
        var offset: Int
        var uid: String
        var segment: FoldSegment
        var text: NSString
        init(offset: Int, uid: String, segment: FoldSegment) {
            self.offset = offset; self.uid = uid
            text = NSString(string: segment.text)
            var s = segment; s.text = ""
            self.segment = s
        }
    }

    /// The hidden texts, in storage order (a tie keeps the order they were made in).
    private(set) var hidden: [Hidden] = []
    /// Per hidden text: the table-layer offset of its insertion point, where it starts in the mirror, and the total length of this and the
    /// ones before it. Worked out when read after a change.
    private var hTable: [Int] = []
    private var hStart: [Int] = []
    private var hCum: [Int] = []
    private var hDirty = false

    /// Storage offset of each table's attachment character, ascending; its table; and where it starts in the mirror.
    private(set) var offsets: [Int] = []
    private(set) var tables: [TableModel] = []
    private(set) var attachments: [AnyObject] = []
    private(set) var starts: [Int] = []
    var storageLength = 0
    /// How many characters the text starts with that are not a turn's (the one-point paragraph `Assembler.assemble` puts first, slice Q3): a copy leaves them out.
    var leading = 0

    var count: Int { offsets.count }
    var hiddenTextCount: Int { hidden.count }

    /// A copy that later appends do not change, for a search off the main thread.
    func snapshot() -> Mirror {
        prepare()
        let m = Mirror()
        m.offsets = offsets; m.tables = tables; m.attachments = attachments; m.starts = starts; m.storageLength = storageLength
        m.hidden = hidden; m.hTable = hTable; m.hStart = hStart; m.hCum = hCum; m.hDirty = false
        return m
    }

    /// The mirror's length: the storage's, plus each table's words less its one attachment character, plus the hidden texts.
    var length: Int {
        prepare()
        return tableLength + (hCum.last ?? 0)
    }

    private var tableLength: Int {
        guard let last = offsets.indices.last else { return storageLength }
        return storageLength + (starts[last] - offsets[last]) + tables[last].mirror.length - 1
    }

    // MARK: Hidden texts

    private func prepare() {
        guard hDirty else { return }
        hDirty = false
        hTable = hidden.map { tableOffset($0.offset) }
        hStart = []; hCum = []
        hStart.reserveCapacity(hidden.count); hCum.reserveCapacity(hidden.count)
        var total = 0
        for (k, h) in hidden.enumerated() {
            hStart.append(hTable[k] + total)
            total += h.text.length
            hCum.append(total)
        }
    }

    /// How many hidden texts are inserted before or at the storage character `s`, and so how much text they add before it.
    private func hiddenCount(upTo s: Int) -> Int {
        var lo = 0, hi = hidden.count
        while lo < hi { let mid = (lo + hi) / 2; if hidden[mid].offset <= s { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    private func hiddenBefore(_ s: Int) -> Int {
        prepare()
        let n = hiddenCount(upTo: s)
        return n > 0 ? hCum[n - 1] : 0
    }

    /// Where table `i` starts in the mirror, hidden texts before it counted.
    func tableStart(_ i: Int) -> Int { starts[i] + hiddenBefore(offsets[i]) }

    /// Put the hidden texts in place of the ones there (sorted by offset, a tie in the order made).
    func setHidden(_ items: [Hidden]) { hidden = items; hDirty = true }

    func clearHidden() { if !hidden.isEmpty { hidden = []; hDirty = true } }

    /// Forget the hidden texts of turns that are being replaced.
    func removeHidden(uids: Set<String>) {
        guard !hidden.isEmpty, !uids.isEmpty else { return }
        let kept = hidden.filter { !uids.contains($0.uid) }
        if kept.count != hidden.count { hidden = kept; hDirty = true }
    }

    /// Put hidden texts in order into the ones there (a tie goes after the ones already at that offset).
    func addHidden(_ items: [Hidden]) {
        guard !items.isEmpty else { return }
        for h in items { hidden.insert(h, at: hiddenCount(upTo: h.offset)) }
        hDirty = true
    }

    /// Record a table whose attachment character sits at `offset` (offsets must come in ascending order).
    func add(offset: Int, table: TableModel, attachment: AnyObject) {
        let start: Int
        if let last = offsets.indices.last { start = offset + (starts[last] - offsets[last]) + tables[last].mirror.length - 1 } else { start = offset }
        offsets.append(offset); tables.append(table); attachments.append(attachment); starts.append(start)
        hDirty = true
    }

    /// Forget every table at or after a storage offset (the tail of the text is being replaced).
    func truncate(from offset: Int) {
        let keep = lowerBound(offsets, offset)
        offsets.removeSubrange(keep...); tables.removeSubrange(keep...); attachments.removeSubrange(keep...); starts.removeSubrange(keep...)
        hDirty = true
    }

    /// A range of the storage (one turn) was replaced by a text of `newLength` characters holding these tables, at storage offsets in the
    /// new text: forget the tables in the old range, shift the later ones by the change in length, and put the new ones in their place.
    func replace(range: NSRange, newLength: Int, with news: [(offset: Int, table: TableModel, attachment: AnyObject)]) {
        let lo = lowerBound(offsets, range.location)
        let hi = lowerBound(offsets, range.location + range.length)
        let delta = newLength - range.length
        offsets.replaceSubrange(lo..<hi, with: news.map(\.offset))
        tables.replaceSubrange(lo..<hi, with: news.map(\.table))
        attachments.replaceSubrange(lo..<hi, with: news.map(\.attachment))
        starts.replaceSubrange(lo..<hi, with: [Int](repeating: 0, count: news.count))
        if delta != 0 { for k in (lo + news.count)..<offsets.count { offsets[k] += delta } }
        storageLength += delta
        for k in lo..<offsets.count {
            starts[k] = k == 0 ? offsets[0] : offsets[k] + (starts[k - 1] - offsets[k - 1]) + tables[k - 1].mirror.length - 1
        }
        // The hidden texts of the turns after the range move with them (the replaced turn's own were forgotten by `removeHidden`).
        if delta != 0 { for k in hidden.indices where hidden[k].offset >= range.location + range.length { hidden[k].offset += delta } }
        hDirty = true
    }

    private func lowerBound(_ xs: [Int], _ x: Int) -> Int {
        var lo = 0, hi = xs.count
        while lo < hi { let mid = (lo + hi) / 2; if xs[mid] < x { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    /// The first table whose attachment is at or after a storage offset.
    func firstTable(atOrAfter s: Int) -> Int { lowerBound(offsets, s) }

    /// The table at a storage offset, if that character is a table's.
    func tableIndex(atStorage s: Int) -> Int? {
        let i = lowerBound(offsets, s)
        return i < offsets.count && offsets[i] == s ? i : nil
    }

    /// The table layer's offset of a storage offset (no hidden text): the attachment character of table i maps to the table's first word.
    private func tableOffset(_ s: Int) -> Int {
        let i = lowerBound(offsets, s)  // tables strictly before s
        guard i > 0 else { return s }
        let j = i - 1
        return s + (starts[j] - offsets[j]) + tables[j].mirror.length - 1
    }

    /// Mirror offset of a storage offset. The attachment character of table i maps to the table's first word; a hidden text inserted before
    /// the character comes before it.
    func mirrorOffset(_ s: Int) -> Int { tableOffset(s) + hiddenBefore(s) }

    enum Place {
        case text(Int)
        case table(Int, Int)
        /// In hidden text k, at an offset in its words.
        case fold(Int, Int)
    }

    private func tablePlace(_ m: Int) -> Place {
        var lo = 0, hi = starts.count
        while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= m { lo = mid + 1 } else { hi = mid } }
        let i = lo - 1  // last table starting at or before m
        guard i >= 0 else { return .text(m) }
        let len = tables[i].mirror.length
        if m < starts[i] + len { return .table(i, m - starts[i]) }
        return .text(m - (starts[i] - offsets[i]) - len + 1)
    }

    /// Where a mirror offset falls: in the text (a storage offset), in table i at an offset in its words, or in a hidden text.
    func place(_ m: Int) -> Place {
        prepare()
        var lo = 0, hi = hStart.count
        while lo < hi { let mid = (lo + hi) / 2; if hStart[mid] <= m { lo = mid + 1 } else { hi = mid } }
        let k = lo - 1  // last hidden text starting at or before m
        if k >= 0, m < hStart[k] + hidden[k].text.length { return .fold(k, m - hStart[k]) }
        return tablePlace(m - (k >= 0 ? hCum[k] : 0))
    }

    /// The storage range a mirror range covers. A part inside a table covers its attachment character; hidden text covers no character, only
    /// the point it is inserted at.
    func storageRange(_ r: NSRange) -> NSRange {
        func startOf(_ m: Int) -> Int { switch place(m) { case .text(let s): return s; case .table(let i, _): return offsets[i]; case .fold(let k, _): return hidden[k].offset } }
        func endOf(_ last: Int) -> Int { switch place(last) { case .text(let s): return s + 1; case .table(let i, _): return offsets[i] + 1; case .fold(let k, _): return hidden[k].offset } }
        let a = startOf(r.location)
        if r.length == 0 { return NSRange(location: a, length: 0) }
        return NSRange(location: a, length: max(0, endOf(r.location + r.length - 1) - a))
    }

    func mirrorRange(_ r: NSRange) -> NSRange {
        let a = mirrorOffset(r.location)
        let b = r.length == 0 ? a : mirrorOffset(r.location + r.length - 1) + (tableIndex(atStorage: r.location + r.length - 1).map { tables[$0].mirror.length } ?? 1)
        return NSRange(location: a, length: b - a)
    }

    /// What a copy of a storage range writes as text: the characters, with each table's words in place of its attachment.
    func copyText(_ storage: NSString, range r: NSRange) -> String { Self.normalize(raw(storage, range: afterLeading(r))) }

    /// The range without the text's own first character(s): a select-all copy is the turns' words alone.
    private func afterLeading(_ r: NSRange) -> NSRange {
        guard leading > 0, r.location < leading else { return r }
        let cut = min(leading - r.location, r.length)
        return NSRange(location: r.location + cut, length: r.length - cut)
    }

    /// The same, from the text with its attributes: the reader's own labels in the range (a fold's line, "Show less", a run's row, a code
    /// box's Copy line) are left out, as the link of each says (`ReaderAction`), never by its words.
    func copyText(_ storage: NSAttributedString, range r: NSRange) -> String {
        let ns = storage.string as NSString
        var out = ""
        for k in Self.keptRanges(storage, range: afterLeading(r)) { out += raw(ns, range: k) }
        return Self.normalize(out)
    }

    private func raw(_ storage: NSString, range r: NSRange) -> String {
        var out = ""
        var at = r.location
        var i = lowerBound(offsets, r.location)
        let end = r.location + r.length
        while i < offsets.count && offsets[i] < end {
            if offsets[i] > at { out += storage.substring(with: NSRange(location: at, length: offsets[i] - at)) }
            out += tables[i].mirror.text
            at = offsets[i] + 1
            i += 1
        }
        if end > at { out += storage.substring(with: NSRange(location: at, length: end - at)) }
        return out
    }

    /// A code box's lines are joined by the line separator (one paragraph); copied, they are lines. The one attachment character left once the
    /// tables are words is a step row's gap (`RowGap`): copied, two spaces.
    private static func normalize(_ s: String) -> String {
        var s = s
        if s.contains("\u{2028}") { s = s.replacingOccurrences(of: "\u{2028}", with: "\n") }
        if s.contains("\u{FFFC}") { s = s.replacingOccurrences(of: "\u{FFFC}", with: "  ") }
        // The spaces that set a button apart (`TurnTextMaker.gap`: en, em and thin spaces, which the maker alone puts in a built turn) are one ordinary space in a copy.
        // Other characters, a no-break space in your own words among them, copy as they are.
        if s.contains(where: { "\u{2002}\u{2003}\u{2009}".contains($0) }) {
            s = s.replacingOccurrences(of: "[\u{2002}\u{2003}\u{2009}]+", with: " ", options: .regularExpression)
        }
        return s
    }

    /// Text that holds no table, as find reads it: a step row's gap is one space, so a query finds the same with its run closed or open.
    static func spaced(_ s: String) -> String { s.replacingOccurrences(of: "\u{FFFC}", with: " ") }

    /// The text view's characters as find reads them, at the same offsets: a step row's gap is a space, a table's character stays.
    func findText(_ storage: NSString) -> NSString {
        let out = NSMutableString(string: Self.spaced(storage as String))
        for o in offsets { out.replaceCharacters(in: NSRange(location: o, length: 1), with: "\u{FFFC}") }
        return out
    }

    /// The parts of a range that are the reader's own labels: a fold's line with the newline that ends it, the line of a code box that
    /// holds Copy and the buttons of a faded copy. A label cut by the range's edge is left out as far as the range covers it.
    static func labelRanges(_ storage: NSAttributedString, in r: NSRange) -> [NSRange] {
        guard r.length > 0, r.location >= 0, NSMaxRange(r) <= storage.length else { return [] }
        let ns = storage.string as NSString
        // Whole paragraphs: a label run is found even when the range starts in the middle of its line.
        let scan = ns.paragraphRange(for: r)
        var out: [NSRange] = []
        storage.enumerateAttribute(.link, in: scan, options: []) { v, run, _ in
            guard let url = v as? URL, let action = ReaderAction(url) else { return }
            switch action {
            case .toggle:
                var e = NSMaxRange(run)
                if e < ns.length, ns.character(at: e) == 0x0A { e += 1 }
                out.append(NSRange(location: run.location, length: e - run.location))
            case .sent:
                out.append(run)
            case .copyCode:
                // Copy's whole line.
                out.append(ns.paragraphRange(for: NSRange(location: run.location, length: 0)))
            default: break
            }
        }
        return out
    }

    /// The range less its labels, in order.
    static func keptRanges(_ storage: NSAttributedString, range r: NSRange) -> [NSRange] {
        var kept: [NSRange] = []
        var at = r.location
        let end = NSMaxRange(r)
        for l in labelRanges(storage, in: r).sorted(by: { $0.location < $1.location }) {
            let a = max(l.location, at), b = min(NSMaxRange(l), end)
            guard b > a else { continue }
            if a > at { kept.append(NSRange(location: at, length: a - at)) }
            at = b
        }
        if end > at { kept.append(NSRange(location: at, length: end - at)) }
        return kept
    }

    /// The same as rich text: the storage's attributes, a table as its words in the body font, the reader's own labels left out.
    func copyAttributed(_ storage: NSAttributedString, range r: NSRange, tableAttributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for k in Self.keptRanges(storage, range: afterLeading(r)) {
            var at = k.location
            var i = lowerBound(offsets, k.location)
            let end = NSMaxRange(k)
            while i < offsets.count && offsets[i] < end {
                if offsets[i] > at { out.append(storage.attributedSubstring(from: NSRange(location: at, length: offsets[i] - at))) }
                out.append(NSAttributedString(string: tables[i].mirror.text, attributes: tableAttributes))
                at = offsets[i] + 1
                i += 1
            }
            if end > at { out.append(storage.attributedSubstring(from: NSRange(location: at, length: end - at))) }
        }
        out.mutableString.replaceOccurrences(of: "\u{FFFC}", with: "  ", options: [], range: NSRange(location: 0, length: out.length))
        out.removeAttribute(.attachment, range: NSRange(location: 0, length: out.length))
        // The spaces that set a button apart are one ordinary space in rich text too (as `normalize` makes them in plain text).
        let ms = out.mutableString
        if ms.rangeOfCharacter(from: Self.setApart).location != NSNotFound {
            _ = ms.replaceOccurrences(of: "[\u{2002}\u{2003}\u{2009}]+", with: " ", options: .regularExpression, range: NSRange(location: 0, length: ms.length))
        }
        return out
    }

    private static let setApart = CharacterSet(charactersIn: "\u{2002}\u{2003}\u{2009}")

    /// Every match of q in the mirror (case and diacritics ignored), as mirror ranges in order. A match is in the text, in one table's words,
    /// or in one run of one hidden text (a match across a fold's insertion point, or across a label that was left out, is not one).
    func search(_ q: String, in storage: NSString) -> [NSRange] {
        guard !q.isEmpty else { return [] }
        prepare()
        let opts: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var text: [NSRange] = []
        var from = 0
        let read = findText(storage)
        let n = read.length
        while from < n {
            let r = read.range(of: q, options: opts, range: NSRange(location: from, length: n - from))
            if r.location == NSNotFound { break }
            // A hidden text inserted inside the match would sit in the middle of it in the mirror: not one match.
            let first = hiddenCount(upTo: r.location)
            let straddles = first < hidden.count && hidden[first].offset < r.location + r.length
            if !straddles { text.append(NSRange(location: mirrorOffset(r.location), length: r.length)) }
            from = r.location + r.length
        }
        var extra: [NSRange] = []
        for (i, t) in tables.enumerated() {
            let words = t.mirror.text as NSString
            let base = tableStart(i)
            var f = 0
            while f < words.length {
                let r = words.range(of: q, options: opts, range: NSRange(location: f, length: words.length - f))
                if r.location == NSNotFound { break }
                extra.append(NSRange(location: base + r.location, length: r.length)); f = r.location + r.length
            }
        }
        for (k, h) in hidden.enumerated() {
            var f = 0
            while f < h.text.length {
                let r = h.text.range(of: q, options: opts, range: NSRange(location: f, length: h.text.length - f))
                if r.location == NSNotFound { break }
                if let a = h.segment.piece(at: r.location), let b = h.segment.piece(at: r.location + r.length - 1), a.piece == b.piece {
                    extra.append(NSRange(location: hStart[k] + r.location, length: r.length))
                }
                f = r.location + r.length
            }
        }
        if extra.isEmpty { return text }
        extra.sort { $0.location < $1.location }
        var out: [NSRange] = []
        out.reserveCapacity(text.count + extra.count)
        var a = 0, b = 0
        while a < text.count || b < extra.count {
            if b >= extra.count || (a < text.count && text[a].location < extra[b].location) { out.append(text[a]); a += 1 } else { out.append(extra[b]); b += 1 }
        }
        return out
    }

    /// The piece of the mirror around offset m that is one run of text, one table or one hidden text, as NSTextFinder's client reads it.
    func segment(at m: Int, storage: NSString) -> (text: String, range: NSRange, isTable: Bool, isFold: Bool) {
        prepare()
        switch place(m) {
        case .fold(let k, _):
            return (hidden[k].text as String, NSRange(location: hStart[k], length: hidden[k].text.length), false, true)
        case .table(let i, _):
            return (tables[i].mirror.text, NSRange(location: tableStart(i), length: tables[i].mirror.length), true, false)
        case .text(let s):
            let k = lowerBound(offsets, s)  // the next table at or after s
            var a = k > 0 ? offsets[k - 1] + 1 : 0
            var b = k < offsets.count ? offsets[k] : storage.length
            // A hidden text is inserted before the character at its offset: the text before it ends there and the text after it starts there.
            let h = hiddenCount(upTo: s)
            if h > 0 { a = max(a, hidden[h - 1].offset) }
            if h < hidden.count { b = min(b, hidden[h].offset) }
            let ms = mirrorOffset(a)
            return (Self.spaced(storage.substring(with: NSRange(location: a, length: b - a))), NSRange(location: ms, length: b - a), false, false)
        }
    }

    /// A hit inside table i, as the cell and the range in that cell's words.
    func cellHit(table i: Int, range r: NSRange) -> TableFindState.Hit {
        let t = tables[i]
        let at = t.locate(r.location - tableStart(i))
        let cellLength = t.cellText(at.row, at.col).utf16.count
        return TableFindState.Hit(row: at.row, col: at.col, start: at.inCell, length: min(r.length, max(0, cellLength - at.inCell)))
    }
}
