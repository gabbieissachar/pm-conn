// The per-turn build cache (decision NR9): every built turn (TurnText) of a conversation in one binary file, keyed by the turn's uid
// and a hash of what it is built from (and the builder's version, `Turn.hash`). Opening a conversation takes each turn whose hash
// matches from here and builds only the rest; the file is written again in the background. A file that is missing, from another
// version, cut short or damaged reads as empty: the turns are built again and the file rewritten, never a crash.
// Foundation only: macOS and iOS.
import Foundation

enum BuildCache {
    static let magic: UInt32 = 0x434E_5243  // "CNRC"
    /// 2: every count is 32 bits (a turn with more than 65,535 links, rows or cells trapped the 16-bit counts of format 1).
    /// 3: each table keeps its columns' alignment.
    /// 4: a paragraph's tail indent, and a style's tag and box flag (slice B's chrome).
    /// 5: a style's box tint, the asks box over a folded asking reply (slice C4). Slice C5's `refs` flag is bit 16 of the same flags byte, so the layout
    /// of the file is the same (the text version tells a turn built without it).
    /// 6: a paragraph's reading width, the longest a line of prose runs, and its line height ratio (slice Q2).
    /// 7: a style's card byte (the bubble or card its paragraph sits in), its pill byte, and a paragraph's cap origin (slice Q3).
    /// 8: a run's decoration (parity slice Q8), on top of slice Q3's bytes. Slice Q6 also took 8, for another layout: a style's row byte.
    /// 9: both together, a run's decoration (slice Q8) and a style's row byte, the page's wake-up and divider shapes (slice Q6). The two slices each took 8 for a layout of their own, so a file of either reads as stale.
    /// 8 once more, for a third layout: a style's flex byte, the role of a run in a header line that is laid out for the width in force (slice Q3b).
    /// 10: all three together, a run's decoration (slice Q8), a style's row byte (slice Q6) and a style's flex byte (slice Q3b). The slices each took 8 for a layout of their own, and a build of the first two took 9, so a file of any of them reads as stale.
    static let format: UInt32 = 10

    /// Whether a decoded turn can be assembled: its runs cover its text exactly and name styles, links and tables it has.
    static func valid(_ t: TurnText) -> Bool {
        guard t.text.utf16.count == t.length else { return false }
        var sum = 0
        for r in t.runs {
            guard r.length > 0, Int(r.style) < t.styles.count, r.link < Int32(t.links.count), r.table < Int32(t.tables.count) else { return false }
            if r.table >= 0 && r.length != 1 { return false }
            sum += Int(r.length)
        }
        return sum == t.length
    }

    // MARK: Files

    /// The file of one conversation in a cache folder. The id is the reader's conversation id; any other character is replaced.
    static func file(_ dir: URL, id: String) -> URL {
        let safe = String(id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_" }.prefix(80))
        return dir.appendingPathComponent((safe.isEmpty ? "_" : safe) + ".turns")
    }

    static func load(_ dir: URL?, id: String) -> [String: TurnText] {
        guard let dir, let data = try? Data(contentsOf: file(dir, id: id), options: .mappedIfSafe) else { return [:] }
        return decode(data)
    }

    /// Writes atomically (a reader never sees half a file). A folder that cannot be written is not an error: the reader works without it.
    @discardableResult
    static func save(_ turns: [TurnText], dir: URL?, id: String) -> Bool {
        guard let dir else { return false }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try encode(turns).write(to: file(dir, id: id), options: .atomic)
            return true
        } catch { return false }
    }

    /// Puts freshly built turns into a conversation's file: the file's turns and the fresh ones, in `order`; a turn in neither is left
    /// out (it is built again at the next open).
    static func merge(dir: URL?, id: String, order: [String], fresh: [String: TurnText]) {
        guard dir != nil else { return }
        let old = load(dir, id: id)
        save(order.compactMap { fresh[$0] ?? old[$0] }, dir: dir, id: id)
    }

    // MARK: Writing

    struct Writer {
        var d = Data()
        mutating func u8(_ v: UInt8) { d.append(v) }
        mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        mutating func f32(_ v: Float) { u32(v.bitPattern) }
        mutating func str(_ s: String) { var s = s; s.withUTF8 { b in u32(UInt32(b.count)); d.append(contentsOf: b) } }
    }

    static func encode(_ turns: [TurnText]) -> Data {
        var w = Writer()
        // A turn built with a part of it opened is the reader's state, not what the build cache keeps: it holds the folded form only.
        let turns = turns.filter { !$0.opened }
        w.u32(magic); w.u32(format); w.u32(UInt32(turns.count))
        for t in turns {
            w.str(t.uid); w.u64(t.hash); w.str(t.text); w.u32(UInt32(t.length))
            w.u32(UInt32(t.runs.count))
            for r in t.runs { w.i32(r.length); w.u16(r.style); w.i32(r.link); w.i32(r.table); w.u16(r.deco.rawValue) }
            w.u32(UInt32(t.styles.count))
            for s in t.styles {
                w.f32(s.font.size); w.u8((s.font.bold ? 1 : 0) | (s.font.italic ? 2 : 0) | (s.font.mono ? 4 : 0))
                w.u8(s.color.rawValue)
                w.f32(s.para.indent); w.f32(s.para.head); w.f32(s.para.before); w.f32(s.para.after); w.f32(s.para.tab); w.f32(s.para.tail); w.f32(s.para.measure); w.f32(s.para.line); w.f32(s.para.capFrom)
                w.u8((s.codeBack ? 1 : 0) | (s.strike ? 2 : 0) | (s.box ? 4 : 0) | (s.boxTint ? 8 : 0) | (s.refs ? 16 : 0) | (s.askCard.rawValue << 5))
                w.u8(s.tag.rawValue)
                w.u8(s.card); w.u8(s.pill); w.u8(s.row); w.u8(s.flex)
            }
            w.u32(UInt32(t.links.count))
            for l in t.links { w.str(l) }
            w.u32(UInt32(t.tables.count))
            for table in t.tables {
                w.u32(UInt32(table.align.count))
                for a in table.align { w.u8(a) }
                w.u32(UInt32(table.rows.count))
                for row in table.rows {
                    w.u32(UInt32(row.count))
                    for cell in row {
                        w.u32(UInt32(cell.count))
                        for i in cell {
                            w.u8((i.bold ? 1 : 0) | (i.italic ? 2 : 0) | (i.code ? 4 : 0) | (i.strike ? 8 : 0) | (i.image ? 16 : 0))
                            w.str(i.text); w.str(i.link?.absoluteString ?? "")
                        }
                    }
                }
            }
        }
        return w.d
    }

    // MARK: Reading

    struct Short: Error {}

    /// Reads with every length checked against what is left: a file cut short or damaged throws, it never reads past the end.
    struct Reader {
        let p: UnsafeRawBufferPointer
        var at = 0
        mutating func need(_ n: Int) throws { if n < 0 || at + n > p.count { throw Short() } }
        mutating func u8() throws -> UInt8 { try need(1); defer { at += 1 }; return p[at] }
        mutating func u16() throws -> UInt16 { try need(2); defer { at += 2 }; return UInt16(littleEndian: p.loadUnaligned(fromByteOffset: at, as: UInt16.self)) }
        mutating func u32() throws -> UInt32 { try need(4); defer { at += 4 }; return UInt32(littleEndian: p.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        mutating func i32() throws -> Int32 { try need(4); defer { at += 4 }; return Int32(littleEndian: p.loadUnaligned(fromByteOffset: at, as: Int32.self)) }
        mutating func u64() throws -> UInt64 { try need(8); defer { at += 8 }; return UInt64(littleEndian: p.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
        mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
        mutating func str() throws -> String {
            let n = Int(try u32())
            try need(n)
            defer { at += n }
            return String(decoding: UnsafeRawBufferPointer(rebasing: p[at..<(at + n)]), as: UTF8.self)
        }
    }

    /// Every cached turn, by uid.
    static func decode(_ data: Data) -> [String: TurnText] {
        (try? data.withUnsafeBytes { raw -> [String: TurnText] in
            var r = Reader(p: raw)
            guard raw.count >= 12, try r.u32() == magic, try r.u32() == format else { return [:] }
            let n = Int(try r.u32())
            var out: [String: TurnText] = [:]
            out.reserveCapacity(min(n, 100_000))
            for _ in 0..<n {
                var t = TurnText(uid: try r.str(), hash: try r.u64())
                t.text = try r.str(); t.length = Int(try r.u32())
                let runs = Int(try r.u32())
                t.runs.reserveCapacity(min(runs, 100_000))
                for _ in 0..<runs { t.runs.append(Run(length: try r.i32(), style: try r.u16(), link: try r.i32(), table: try r.i32(), deco: Deco(rawValue: try r.u16()))) }
                let styles = Int(try r.u32())
                for _ in 0..<styles {
                    let size = try r.f32(); let ff = try r.u8()
                    let color = ColorKey(rawValue: try r.u8()) ?? .label
                    let para = ParaKey(indent: try r.f32(), head: try r.f32(), before: try r.f32(), after: try r.f32(), tab: try r.f32(), tail: try r.f32(), measure: try r.f32(), line: try r.f32(), capFrom: try r.f32())
                    let sf = try r.u8()
                    let tag = TagKind(rawValue: try r.u8()) ?? .none
                    let card = try r.u8(), pill = try r.u8(), row = try r.u8(), flex = try r.u8()
                    t.styles.append(StyleKey(font: FontKey(size: size, bold: ff & 1 != 0, italic: ff & 2 != 0, mono: ff & 4 != 0), color: color, para: para, codeBack: sf & 1 != 0, strike: sf & 2 != 0, tag: tag, box: sf & 4 != 0, boxTint: sf & 8 != 0, askCard: CardBox(rawValue: sf >> 5) ?? .off, refs: sf & 16 != 0,
                                            card: card, pill: pill, row: row, flex: flex))
                }
                let links = Int(try r.u32())
                for _ in 0..<links { t.links.append(try r.str()) }
                let tables = Int(try r.u32())
                for _ in 0..<tables {
                    var align: [UInt8] = []
                    for _ in 0..<Int(try r.u32()) { align.append(try r.u8()) }
                    var rows: [[[Inline]]] = []
                    for _ in 0..<Int(try r.u32()) {
                        var row: [[Inline]] = []
                        for _ in 0..<Int(try r.u32()) {
                            var cell: [Inline] = []
                            for _ in 0..<Int(try r.u32()) {
                                let f = try r.u8()
                                var i = Inline(text: try r.str())
                                i.bold = f & 1 != 0; i.italic = f & 2 != 0; i.code = f & 4 != 0; i.strike = f & 8 != 0; i.image = f & 16 != 0
                                let l = try r.str(); if !l.isEmpty { i.link = URL(string: l) }
                                cell.append(i)
                            }
                            row.append(cell)
                        }
                        rows.append(row)
                    }
                    t.tables.append(TableModel(allRows: rows, align: align))
                }
                // A record whose runs do not add up to its text (a damaged file that still parses) is left out and built again.
                if valid(t) { out[t.uid] = t }
            }
            return out
        }) ?? [:]
    }
}


/// Builds the turns of a conversation, taking every turn the cache holds unchanged and building the rest on all cores.
enum TurnBuild {
    struct Stats { var cached = 0; var built = 0 }

    /// `open` names, by turn id, the parts a reader has unfolded: such a turn is built again with them open and never taken from (or kept
    /// in) the cache, which holds the folded form. `buttons` are the per-turn buttons the reader draws.
    static func build(_ turns: [Turn], cached: [String: TurnText], open: [String: Set<String>] = [:], buttons: [TurnButton] = TurnButtons.all, parallel: Bool = true) -> ([TurnText], Stats) {
        var out = [TurnText?](repeating: nil, count: turns.count)
        var missing: [Int] = []
        for (i, t) in turns.enumerated() {
            if open[t.uid] == nil, let c = cached[t.uid], c.hash == t.hash { out[i] = c } else { missing.append(i) }
        }
        if !missing.isEmpty {
            let built = UnsafeMutableBufferPointer<TurnText?>.allocate(capacity: missing.count)
            built.initialize(repeating: nil)
            let chunk = 16
            if parallel {
                DispatchQueue.concurrentPerform(iterations: (missing.count + chunk - 1) / chunk) { c in
                    for k in (c * chunk)..<min(missing.count, (c + 1) * chunk) { built[k] = TurnTextMaker.make(turns[missing[k]], open: open[turns[missing[k]].uid] ?? [], buttons: buttons) }
                }
            } else {
                for k in 0..<missing.count { built[k] = autoreleasepool { TurnTextMaker.make(turns[missing[k]], open: open[turns[missing[k]].uid] ?? [], buttons: buttons) } }
            }
            for (k, i) in missing.enumerated() { out[i] = built[k] }
            built.deinitialize(); built.deallocate()
        }
        return (out.map { $0! }, Stats(cached: turns.count - missing.count, built: missing.count))
    }
}
