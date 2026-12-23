// The words a closed fold hides, as find sees them (slice F1, ROADMAP N117). A turn's closed folds (a long reply, a long message, a run of tool
// steps, "N earlier messages") keep their text out of the storage, so the system find bar cannot see it. This file works out, for one turn and
// the parts of it that are open now, what each closed fold would show if it were opened, where that text would sit once it is, and which
// keys to open to get there. The Mirror inserts these texts into what find searches; a match in one opens the fold (`ReaderController.reveal`).
//
// The text is not worked out from the markdown a second time. Each part of the turn (the reply, one message, one run, the earlier messages)
// is built twice with the text maker's own functions into scratch builders, once as it is and once with the fold open; what the open form
// has and the closed form does not is the hidden text, less the reader's own labels (a fold's line, "Show less"), with each table as its
// words. So it is, by construction, the words that appear when the fold opens, and its place in the opened text is known exactly.
// Pure: any thread. Foundation only: macOS and iOS.
import Foundation

struct FoldSegment: Equatable, Sendable {
    /// Where the part's toggle line sits in it: the part ends with it (a reply, a message: its "Show full reply" line closes the part), or
    /// begins with it (a run's row, the earlier messages' line).
    enum Anchor: Equatable, Sendable { case partStart, partEnd }

    /// A run of the hidden text that is one run of the opened part's text (a table is one piece: its words stand for its attachment character).
    struct Piece: Equatable, Sendable {
        var virtual: Int
        var open: Int
        var length: Int
        var table: Bool
        /// Of a table piece: how many of the table's words the closed part already shows (a table cut short at the clip's height).
        var skip = 0
    }

    /// The key of the toggle line that finds the part in the turn's text, open or closed. A fold inside another has its line only once the
    /// outer fold is open: until then its text is put at the end of the outer fold's line (`keys[0]`).
    var anchorKey: String
    var anchor: Anchor
    /// What to open, outermost first, to show the text; keys already open are left.
    var keys: [String]
    /// How many characters of the part as it is now come before the point where the hidden text belongs, and how long the part is now and
    /// open (UTF-16 units).
    var before: Int
    var closedLength: Int
    var openLength: Int
    /// The hidden words, and where each run of them sits in the opened part.
    var text: String
    var pieces: [Piece]

    /// The piece holding an offset of `text`, and how far into it.
    func piece(at v: Int) -> (piece: Piece, inside: Int)? {
        var lo = 0, hi = pieces.count
        while lo < hi { let mid = (lo + hi) / 2; if pieces[mid].virtual + pieces[mid].length <= v { lo = mid + 1 } else { hi = mid } }
        guard lo < pieces.count, pieces[lo].virtual <= v else { return nil }
        return (pieces[lo], v - pieces[lo].virtual)
    }
}

enum FoldText {
    /// A segment with the two forms of its part it was made from (for a test that holds them against the turn's real text).
    struct Detail { var segment: FoldSegment; var actual: TurnText; var target: TurnText }

    static func segments(turn t: Turn, open: Set<String>, width: CGFloat = Clip.width, pass: ClipPass = ClipPass()) -> [FoldSegment] {
        details(turn: t, open: open, width: width, pass: pass).map(\.segment)
    }

    /// `pass` is where the folded texts of the forms are cut: a text that two forms hold is laid out once.
    static func details(turn t: Turn, open: Set<String>, width: CGFloat = Clip.width, pass: ClipPass = ClipPass()) -> [Detail] {
        var out: [Detail] = []
        // Each form as the column shows it: inside the bubble or card it sits in, whose edges decide where its lines wrap, and a closed fold's text
        // cut at the clip's height. No paragraph of it starts the group: the line with the time does.
        func scratch(_ group: CardKind?, _ f: (inout TurnTextBuilder) -> Void) -> TurnText {
            var b = TurnTextBuilder(uid: "", hash: 0)
            b.paths = t.machine == nil  // as the turn's own text draws them
            if let group { b.beginGroup(group); b.group?.startPending = false }
            f(&b)
            b.endGroup()
            return b.out.clipped(width: width, pass: pass)
        }
        let card = TurnTextMaker.replyKind(t), bubble = TurnTextMaker.bubbleKind(t)
        func add(_ key: String, _ anchor: FoldSegment.Anchor, _ keys: [String], actual: TurnText, base: TurnText, target: TurnText) {
            if let s = segment(anchorKey: key, anchor: anchor, keys: keys, actual: actual, base: base, target: target) { out.append(Detail(segment: s, actual: actual, target: target)) }
        }

        // The reply (a reply that asks you something still open folds like any other, slice C4: the box over it is not part of the fold).
        if !open.contains("reply"), t.replyWords > Clip.limitWords {
            let blocks = Markdown.blocks(t.reply)
            func reply(_ o: Set<String>) -> TurnText {
                scratch(card) { TurnTextMaker.foldable(blocks, words: t.replyWords, key: "reply", noun: "reply", open: o, foldable: true, look: .reply, into: &$0) }
            }
            let closed = reply(open)
            add("reply", .partEnd, ["reply"], actual: closed, base: closed, target: reply(open.union(["reply"])))
        }

        // A long message of yours (slice Q8).
        if !open.contains("message"), Clip.words(t.message) > Clip.messageLimit {
            func message(_ o: Set<String>) -> TurnText { scratch(bubble) { TurnTextMaker.message(of: t, open: o, bubbled: bubble != nil, into: &$0) } }
            let closed = message(open)
            add("message", .partEnd, ["message"], actual: closed, base: closed, target: message(open.union(["message"])))
        }

        // What the turn draws under its reply: messages and runs of steps, the older ones behind one line.
        guard !(t.steps.isEmpty && t.notes.isEmpty) else { return out }
        let flow = StepsView.flow(steps: t.steps, notes: t.notes)

        func draw(_ blocks: [StepsView.Block], _ state: Set<String>, into b: inout TurnTextBuilder) {
            for block in blocks {
                if block.kind == .note { if !block.text.isEmpty { TurnTextMaker.message(block, open: state, into: &b) } } else { TurnTextMaker.run(block, t, open: state, into: &b) }
            }
        }

        /// The folds of some drawn blocks that are closed in `state`; `prefix` are the keys that must be open for the blocks to be drawn at all.
        func nested(_ blocks: [StepsView.Block], _ state: Set<String>, _ prefix: [String]) {
            for block in blocks {
                if block.kind == .note {
                    let key = "note:\(block.at)"
                    guard !block.text.isEmpty, !state.contains(key) else { continue }
                    let closed = scratch(card) { TurnTextMaker.message(block, open: state, into: &$0) }
                    add(key, .partEnd, prefix + [key], actual: closed, base: closed, target: scratch(card) { TurnTextMaker.message(block, open: state.union([key]), into: &$0) })
                } else if let first = block.steps.first {
                    let key = "run:\(first)", all = key + ":all"
                    let hasRest = block.steps.count > StepsView.firstRows
                    func run(_ o: Set<String>) -> TurnText { scratch(card) { TurnTextMaker.run(block, t, open: o, into: &$0) } }
                    if !state.contains(key) {
                        let closed = run(state), first10 = run(state.union([key]))
                        add(key, .partStart, prefix + [key], actual: closed, base: closed, target: first10)
                        if hasRest { add(key, .partStart, prefix + [key, all], actual: closed, base: first10, target: run(state.union([key, all]))) }
                    } else if hasRest, !state.contains(all) {
                        let now = run(state)
                        add(key, .partStart, prefix + [all], actual: now, base: now, target: run(state.union([all])))
                    }
                }
            }
        }

        if flow.earlierMessages > 0 {
            let line = TurnTextMaker.plural(flow.earlierMessages, "earlier message")
            if !open.contains("earlier") {
                let closed = scratch(card) { TurnTextMaker.foldLine(line, key: "earlier", para: TurnTextMaker.p(before: 2, after: 6), look: .earlier, into: &$0) }
                let opened = scratch(card) {
                    TurnTextMaker.foldLine("Hide earlier messages", key: "earlier", para: TurnTextMaker.p(before: 2, after: 6), look: .earlier, into: &$0)
                    draw(flow.earlier, open.union(["earlier"]), into: &$0)
                }
                add("earlier", .partStart, ["earlier"], actual: closed, base: closed, target: opened)
                nested(flow.earlier, open.union(["earlier"]), ["earlier"])
            } else {
                nested(flow.earlier, open, [])
            }
        }
        nested(flow.blocks, open, [])
        return out
    }

    /// The hidden text of one fold: what `target` has past the point where it stops reading like `base` (the part as it is now, or as far
    /// open as the fold below it), less the reader's own labels, with each table as its words. nil when that is nothing but space.
    static func segment(anchorKey: String, anchor: FoldSegment.Anchor, keys: [String], actual: TurnText, base: TurnText, target: TurnText) -> FoldSegment? {
        guard base.text != target.text else { return nil }   // nothing is folded here (a message that is short enough to show whole)
        let a = base.text as NSString, b = target.text as NSString
        // The point where the two forms part: the longest common start, but never into the base's last line (the fold's own line, or "N more
        // steps"), whose words say nothing about what the target shows there.
        var lastLine = 0
        if a.length > 1, let at = base.text.utf16.dropLast().lastIndex(of: 0x0A) { lastLine = base.text.utf16.distance(from: base.text.utf16.startIndex, to: at) + 1 }
        var p = 0
        let limit = min(lastLine, a.length, b.length)
        while p < limit, a.character(at: p) == b.character(at: p) { p += 1 }
        if p < b.length { p = b.rangeOfComposedCharacterSequence(at: p).location }
        guard p < b.length else { return nil }

        // What to leave out of the target from p on: a fold's line with its newline.
        var skips: [(start: Int, end: Int)] = []
        var tables: [(at: Int, words: String)] = []
        var at = 0
        for r in target.runs {
            let end = at + Int(r.length)
            if r.link >= 0, !r.deco.contains(.note), let url = URL(string: target.links[Int(r.link)]), let action = ReaderAction(url), case .toggle = action {
                var e = end
                if e < b.length, b.character(at: e) == 0x0A { e += 1 }
                skips.append((at, e))
            }
            if r.table >= 0 { tables.append((at, target.tables[Int(r.table)].mirror.text)) }
            at = end
        }
        var events: [(start: Int, end: Int, words: String?)] = skips.map { ($0.start, $0.end, nil) } + tables.map { ($0.at, $0.at + 1, $0.words) }
        events.sort { $0.start < $1.start }

        var text = ""
        var pieces: [FoldSegment.Piece] = []
        var v = 0
        // A table the closed part cut short: its other rows are hidden words too.
        var offset = 0
        for r in base.runs {
            if r.table >= 0, offset < p, let full = tables.first(where: { $0.at == offset }) {
                let shown = base.tables[Int(r.table)].mirror
                let all = full.words as NSString
                if all.length > shown.length {
                    let rest = all.substring(from: shown.length)
                    pieces.append(.init(virtual: v, open: offset, length: rest.utf16.count, table: true, skip: shown.length))
                    text += rest; v += rest.utf16.count
                }
            }
            offset += Int(r.length)
        }
        var cursor = p
        func gap(to end: Int) {
            guard end > cursor else { return }
            let s = Mirror.spaced(b.substring(with: NSRange(location: cursor, length: end - cursor)))
            pieces.append(.init(virtual: v, open: cursor, length: end - cursor, table: false))
            text += s; v += end - cursor
        }
        for e in events where e.end > p {
            gap(to: e.start)
            if let words = e.words {
                let n = words.utf16.count
                if e.start >= cursor && n > 0 { pieces.append(.init(virtual: v, open: e.start, length: n, table: true)); text += words; v += n }
            }
            cursor = max(cursor, e.end)
        }
        gap(to: b.length)
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }

        // Where the text belongs in the part as it is now: where the two forms parted; a part that begins with its line takes it after that line.
        var firstLine = actual.length
        if let nl = actual.text.utf16.firstIndex(of: 0x0A) { firstLine = actual.text.utf16.distance(from: actual.text.utf16.startIndex, to: nl) + 1 }
        let before = min(actual.length, anchor == .partStart ? max(p, firstLine) : p)
        return FoldSegment(anchorKey: anchorKey, anchor: anchor, keys: keys, before: before, closedLength: actual.length, openLength: target.length, text: text, pieces: pieces)
    }

    /// The first toggle line of a key in a built turn: its start and end (the newline included), as offsets of the turn's text.
    static func line(of key: String, in t: TurnText) -> (start: Int, end: Int)? {
        let link = ReaderAction.toggle(key).link
        let ns = t.text as NSString
        var at = 0
        for r in t.runs {
            if r.link >= 0, !r.deco.contains(.note), t.links[Int(r.link)] == link {
                let range = ns.paragraphRange(for: NSRange(location: at, length: 0))
                return (range.location, NSMaxRange(range))
            }
            at += Int(r.length)
        }
        return nil
    }
}

/// A flag a build off the main thread looks at between chunks of turns, set when the find bar goes before the build is done.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func stop() { lock.lock(); flag = true; lock.unlock() }
}

enum FoldBuild {
    /// The hidden texts of every turn, on all cores in chunks of turns; a turn the model does not have (nil) has none. Stops at the next chunk
    /// when `stop` is set (what is returned is then not to be used).
    static func segments(_ turns: [Turn?], opens: [Set<String>], width: CGFloat, stop: StopFlag) -> [[FoldSegment]] {
        let n = turns.count
        let out = UnsafeMutableBufferPointer<[FoldSegment]>.allocate(capacity: n)
        out.initialize(repeating: [])
        let chunk = 32
        DispatchQueue.concurrentPerform(iterations: (n + chunk - 1) / chunk) { c in
            guard !stop.stopped else { return }
            // One pass for a chunk: its turns share the attributes of their styles, and a pass belongs to one thread.
            let pass = ClipPass()
            for i in (c * chunk)..<min(n, (c + 1) * chunk) {
                if let t = turns[i] { out[i] = FoldText.segments(turn: t, open: opens[i], width: width, pass: pass) }
            }
        }
        let result = Array(out)
        out.deinitialize(); out.deallocate()
        return result
    }
}
