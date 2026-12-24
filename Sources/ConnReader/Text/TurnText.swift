// One turn's text as plain data: its characters and runs of style keys, links and tables. Any thread can build it, the build cache
// stores it, and Assemble.swift turns a conversation's worth into the text view's storage. A table is one attachment character
// (U+FFFC) whose words the Mirror holds for find and copy (decision NR3=a).
import Foundation

struct Run: Equatable {
    var length: Int32
    var style: UInt16
    /// Index into the turn's links, or -1.
    var link: Int32 = -1
    /// Index into the turn's tables, or -1. A table run is one attachment character.
    var table: Int32 = -1
    /// What it is drawn with beyond its style (`ContentLook.swift`).
    var deco: Deco = []
    /// Of a paragraph that fades: how far its foot is above the end of what shows, and the height that fades (`TurnText.clipped`; not stored).
    var below: Float = 0
    var fade: Float = 0
}

struct TurnText {
    var uid: String
    var hash: UInt64
    var text: String = ""
    var length = 0  // UTF-16 units
    var runs: [Run] = []
    var styles: [StyleKey] = []
    var links: [String] = []
    var tables: [TableModel] = []
    /// Built with a part of the turn opened (a reply shown in full, a run of steps unfolded): the reader's state, never kept in the cache.
    var opened = false
}

/// Which absolute paths in a turn's words are links (`FileRefs`). Another machine's turn names that machine's files, so a link there is only
/// for a file it lists itself: the same words can name another file on this Mac.
enum PathLinks: Equatable {
    /// Any: a conversation of this Mac.
    case every
    /// None: a file shown as a document (the page links none there).
    case off
    /// These and no others.
    case only(Set<String>)

    func links(_ path: String) -> Bool {
        switch self {
        case .every: return true
        case .off: return false
        case .only(let listed): return listed.contains(path)
        }
    }

    /// A turn's own: this Mac's links any path; a far one the files of its machine it lists under the message and the reply, but no HTML page,
    /// which the reader does not show from another machine.
    static func of(_ t: Turn) -> PathLinks {
        guard let machine = t.machine else { return .every }
        let listed = (t.documents + t.inputDocuments).filter { DocBrowse.machine(ofID: $0.id) == machine && DocBrowse.kind(of: $0) != "html" }
        return .only(Set(listed.map(\.path).filter { !$0.isEmpty }))
    }
}

struct TurnTextBuilder {
    var out: TurnText
    private var styleIndex: [StyleKey: UInt16] = [:]
    /// What is being built, not what is stored: the keys the turn's reply names with the id of the turn that asked each (`Turn.keyLinks`, slice C5), and
    /// whether the blocks being drawn are the reply's, where the words of another session and of a key are links.
    var keyLinks: [String: String] = [:]
    var reply = false
    /// Which absolute paths in the words are links.
    var paths = PathLinks.every
    /// What `add` does with what it is given: nothing for a hidden part, a quieter colour for one on show (slice C3, `TurnText+Marks.swift`).
    var gate = PartGate()
    /// The decoration of the block being drawn (a quote): every run added carries it (slice Q8).
    var deco: Deco = []
    /// The bubble or card being built (slice Q3), and whether the next text begins a paragraph.
    var group: Group?
    var atParagraphStart = true
    /// Where the turn's parts sit in its text, as they are made (slice Q5 part B, the search's marks). Only `makeParts` returns it; the cache and the text never hold it.
    var spans: [PartSpan] = []

    /// Builds one part with `body` and notes where it sits in the turn's text (nothing when it added no text: a hidden part).
    mutating func span(_ part: FindPart, _ body: (inout TurnTextBuilder) -> Void) {
        let from = out.length
        body(&self)
        if out.length > from { spans.append(PartSpan(part: part, start: from, end: out.length)) }
    }

    init(uid: String, hash: UInt64) { out = TurnText(uid: uid, hash: hash) }

    mutating func style(_ k: StyleKey) -> UInt16 {
        if let i = styleIndex[k] { return i }
        let i = UInt16(out.styles.count)
        out.styles.append(k); styleIndex[k] = i
        return i
    }

    mutating func add(_ s: String, _ k: StyleKey, link: String? = nil, table: TableModel? = nil, deco extra: Deco = []) {
        guard !s.isEmpty, !gate.skip else { return }
        // In a group every paragraph is its own run, so the group's last paragraph can be found: a text with a line break inside is added a line at a time.
        if group != nil, table == nil, let nl = s.firstIndex(of: "\n"), s.index(after: nl) != s.endIndex {
            var rest = Substring(s)
            while let at = rest.firstIndex(of: "\n") {
                let end = rest.index(after: at)
                add(String(rest[..<end]), k, link: link, deco: extra)
                rest = rest[end...]
            }
            if !rest.isEmpty { add(String(rest), k, link: link, deco: extra) }
            return
        }
        let marks = deco.union(extra)
        var k = gate.muted ? MarkParts.muted(k) : k
        if marks.contains(.quote) { k = ContentLook.quoted(k) }
        let startsParagraph = atParagraphStart
        if var g = group {
            // Keep the words inside the group's rectangle and mark the paragraph. A paragraph's attributes come from its first character, so the mark is on every run.
            k.para.indent += g.left; k.para.head += g.left; k.para.tail += g.right
            if k.para.measure > 0 { k.para.capFrom = g.left }
            if k.para.tab > 0 { k.para.tab += g.left }
            if g.startPending { k.card = g.code | CardCode.start; k.para.before = g.firstBefore + ContentLook.reach(marks); g.startPending = false } else { k.card = g.code }
            if startsParagraph { g.lastParaRun = out.runs.count }
            group = g
        }
        let n = s.utf16.count
        let sid = style(k)
        var lid: Int32 = -1, tid: Int32 = -1
        if let link { lid = Int32(out.links.count); out.links.append(link) }
        if let table { tid = Int32(out.tables.count); out.tables.append(table) }
        if lid < 0, tid < 0, !(group != nil && startsParagraph), let last = out.runs.last, last.style == sid, last.link < 0, last.table < 0, last.deco == marks {
            out.runs[out.runs.count - 1].length += Int32(n)
        } else {
            out.runs.append(Run(length: Int32(n), style: sid, link: lid, table: tid, deco: marks))
        }
        out.text += s
        out.length += n
        atParagraphStart = s.hasSuffix("\n")
    }

    // MARK: Groups (slice Q3)

    /// The paragraphs added between `beginGroup` and `endGroup`: the code every one is marked with, how far the words stay in from each side (on top of the line
    /// fragment padding), the spacing the first paragraph takes before it and the last after it, and where the group is while it is built.
    struct Group {
        var code: UInt8
        var left: Float
        var right: Float
        var firstBefore: Float
        var lastAfter: Float
        var startPending = true
        /// The run where the group's last paragraph so far began, or -1.
        var lastParaRun = -1
    }

    mutating func beginGroup(_ kind: CardKind, queued: Bool = false) {
        let m = CardLook.metrics(kind)
        group = Group(code: kind.rawValue | (queued ? CardCode.queued : 0), left: Float(m.indent), right: Float(m.tail), firstBefore: Float(m.firstBefore), lastAfter: Float(m.lastAfter))
    }

    /// Ends the group: its last paragraph takes the spacing that is the rectangle's bottom padding.
    mutating func endGroup() {
        guard let g = group else { return }
        group = nil
        guard g.lastParaRun >= 0, g.lastParaRun < out.runs.count else { return }
        for i in g.lastParaRun..<out.runs.count {
            var k = out.styles[Int(out.runs[i].style)]
            // A row of steps and "N more steps" are drawn past their words: the card's padding starts under the drawing.
            k.para.after = g.lastAfter + ContentLook.reach(out.runs[i].deco)
            out.runs[i].style = style(k)
        }
    }
}

/// The header's tags, from the page's own rules (`verdictChip`, `typedChip` and the reminder chip in `prototype/template.html`, over `asks.js`).
enum TurnTags {
    struct Chip: Equatable {
        let text: String
        let kind: TagKind
        /// The queue chip ("Queued · 2 of 5"): below 440 pt the page gives it a line of its own (slice Q3b).
        var queue = false
    }

    static func chips(_ t: Turn) -> [Chip] {
        var out: [Chip] = []
        // The ask's state counts only on a needs-you verdict; an ask state not given is read as open (`asks.js`).
        let state: String? = t.verdict == "needs-you" ? (t.askState.isEmpty ? "open" : t.askState) : nil
        if state == "quiet" { out.append(Chip(text: "Asked", kind: .neutral)) }
        else if state == "settled" { out.append(Chip(text: t.settledBy == "chat" && t.typedAsk ? "Answered in chat" : "Answered", kind: .answered)) }
        else if t.verdict == "needs-you" { out.append(Chip(text: "Needs you", kind: .needs)) }
        else if t.verdict == "no-action" { /* nothing to flag */ }
        else if t.answeredBelow { out.append(Chip(text: "Answered below", kind: .neutral)) }
        else { out.append(Chip(text: "No reply", kind: .neutral)) }
        if t.typedAsk { out.append(Chip(text: "Typed ask", kind: .typed)) }
        if t.reminds && t.verdict != "needs-you" { out.append(Chip(text: "Reminds you of open items", kind: .neutral)) }
        return out
    }

    /// The tag's text colour, from the page's chips: yellow for "Needs you", blue for a typed ask, muted for the rest. The page's "Answered" is the same
    /// grey chip as "Asked" (`.chip.answered`); its green is for a settled card in the answer sheet.
    static func color(_ k: TagKind) -> ColorKey {
        switch k { case .needs: return .ask; case .typed, .doc: return .accent; default: return .secondary }
    }
}

public enum TurnTextMaker {
    /// Bump when the way text is built changes: every cached turn is then built again. Each slice that changes built text raises the number and adds its own
    /// id after a `+` (`l2c-4+c5`), so two slices that both raise `l2c-3` to `l2c-4` conflict in git instead of merging into a version that an
    /// older build's cache also carries; on that conflict take the larger number and keep every id. D1 (the Reply button) also raised it, so it is `+d1` too;
    /// C3 (the marks' buttons and hidden parts) raised `l2c-4` to `l2c-5` over all three and added `+c3`. Q2 (the page's palette, type scale, reading width and
    /// date format) raised it to `l2c-6` and added `+q2`. Q3 (the bubbles and cards) raised it to `l2c-7` and added `+q3`. Q10
    /// (a file chip is a link on the iPhone too) raised it to `l2c-7` as well and added `+q10`; where the two met it became `l2c-8`. Parity slice Q8
    /// (folds, steps, code, quotes, lists and pictures) added `+q8` and raised it to `l2c-9`, since a turn cached at `l2c-8` has none of its look. Q6 (the page's
    /// wake-up rows and divider lines) also raised it to `l2c-9`, with `+q6`, and Q3b (the header line's runs carry their role for the layout that follows the width)
    /// also raised it to `l2c-9`, with `+q3b`; where those met the number stayed `l2c-9` and every id is kept. A far turn's buttons and file links
    /// (multi-machine slice X2, part C) added `+x2c`: a far turn cached before it has neither.
    /// Q9 (the Sheet button) added `+q9`; where it met those the number stayed `l2c-9`.
    /// A far turn's answer sheet button and typed-ask cards (slice X2, part D) added `+x2d`.
    public static let version = "l2c-9+c5+d1+c3+q2+q3+q10+q8+q6+q3b+q9+x2c+x2d"

    static let body = FontKey(size: PageTokens.Size.body)
    /// The line of small type under and between the page's parts: the time, the Reply line, a fold's line end (the page's `.who`, 12).
    static let small = FontKey(size: PageTokens.Size.who)
    static let measure = Float(PageTokens.Width.measure)

    /// The page's `fmtWhen` ("Mon, Nov 30 08:03"): the weekday, the month and the day in the page's order (the page reads them from the browser's language, which
    /// for the owner is English), then the time of day on a 24-hour clock.
    static let dateFormat: DateFormatter = makeDateFormat(timeZone: .current)
    static let dateLock = NSLock()

    static func makeDateFormat(timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE, MMM d HH:mm"
        return f
    }

    static func when(_ t: Double?) -> String {
        guard let t, t > 0 else { return "" }
        dateLock.lock(); defer { dateLock.unlock() }
        return dateFormat.string(from: Date(timeIntervalSince1970: t))
    }

    /// The same in a given time zone (a test pins one).
    static func when(_ t: Double, timeZone: TimeZone) -> String {
        makeDateFormat(timeZone: timeZone).string(from: Date(timeIntervalSince1970: t))
    }

    /// `measure`: the paragraph is prose, so a line stops at the page's 35 rem (`.md > p, ul, ol, blockquote, hr, h1-h6`); a table and a code box leave it 0.
    static func p(indent: Float = 0, head: Float? = nil, before: Float = 0, after: Float = 6, tab: Float = 0, tail: Float = 0, measure: Float = 0, line: Float = 0) -> ParaKey {
        ParaKey(indent: indent, head: head ?? indent, before: before, after: after, tab: tab, tail: tail, measure: measure, line: line)
    }

    /// How a run of blocks looks: a reply's own, or an agent's message between its calls (smaller, secondary).
    struct Look {
        var font: FontKey
        var color: ColorKey
        /// The reply's own words: the ones that may name another session or a key (slice C5).
        var reply = false
        /// The page's line height ratio for these blocks where it is not the body's (0 for the default).
        var line: Float = 0
        static let reply = Look(font: TurnTextMaker.body, color: .label, reply: true)
        /// The agent's words between its calls: the page's `.agent-msg`, 15 in the ink colour.
        static let note = Look(font: FontKey(size: PageTokens.Size.agentMessage), color: .label, line: PageTokens.Size.agentMessageLine)
    }

    // MARK: Inline text

    /// A picture is never fetched: it is its description, a link when it has a web address and otherwise plain words with a dotted line and the
    /// address on hover, as the page draws it.
    static func picture(_ i: Inline, font: FontKey, color: ColorKey, para: ParaKey, into b: inout TurnTextBuilder) {
        var f = font
        f.bold = f.bold || i.bold; f.italic = i.italic
        if let link = i.link {
            b.add(i.text, StyleKey(font: f, color: .accent, para: para, strike: i.strike), link: link.absoluteString)
        } else {
            b.add(i.text, StyleKey(font: f, color: color, para: para, strike: i.strike), link: i.address, deco: i.address == nil ? .dotted : [.dotted, .note])
        }
    }

    static func inline(_ inlines: [Inline], font: FontKey, color: ColorKey, para: ParaKey, into b: inout TurnTextBuilder) {
        for i in inlines {
            if i.image { picture(i, font: font, color: color, para: para, into: &b); continue }
            var f = font
            if i.code { f = FontKey(size: PageTokens.Size.code, mono: true) } else { f.bold = f.bold || i.bold; f.italic = i.italic }
            if i.link == nil {
                // An absolute path to a markdown file opens in the Editor (the page's rule: `FileRefs`).
                if i.code, let path = FileRefs.whole(i.text), b.paths.links(path) {
                    b.add(i.text, StyleKey(font: f, color: .accent, para: para, codeBack: true, strike: i.strike), link: ReaderAction.file(path).link)
                    continue
                }
                if b.paths != .off, !i.code {
                    let found = FileRefs.scan(i.text).filter { b.paths.links($0.path) }
                    if !found.isEmpty {
                        let ns = i.text as NSString
                        var at = 0
                        let plain = StyleKey(font: f, color: color, para: para, strike: i.strike)
                        for r in found {
                            if r.start > at { prose(ns.substring(with: NSRange(location: at, length: r.start - at)), plain, into: &b) }
                            b.add(r.path, StyleKey(font: f, color: .accent, para: para, strike: i.strike), link: ReaderAction.file(r.path).link)
                            at = r.end
                        }
                        if at < ns.length { prose(ns.substring(from: at), plain, into: &b) }
                        continue
                    }
                }
            }
            if i.link == nil, !i.code { prose(i.text, StyleKey(font: f, color: color, para: para, strike: i.strike), into: &b); continue }
            let k = StyleKey(font: f, color: i.link != nil ? .accent : color, para: para, codeBack: i.code, strike: i.strike, refs: i.link == nil && b.reply)
            b.add(i.text, k, link: i.link?.absoluteString)
        }
    }

    /// A block's own line breaks as line separators, so it stays one paragraph: its indent and its rule hold on every line.
    static func oneParagraph(_ inlines: [Inline]) -> [Inline] {
        inlines.map { i -> Inline in var j = i; j.text = i.text.replacingOccurrences(of: "\n", with: "\u{2028}"); return j }
    }

    // MARK: Blocks

    /// The three looks of a line that folds: the page's `.more`, `.msgs-earlier` and `.steps-more`.
    enum FoldLook { case more, earlier, moreSteps }

    /// A line the reader can click to fold or unfold: its words, as a link of the reader's own.
    static func foldLine(_ words: String, key: String, para: ParaKey, look: FoldLook = .more, into b: inout TurnTextBuilder) {
        let size = look == .earlier ? ContentLook.earlierSize : PageTokens.Size.more
        let deco: Deco = look == .earlier ? [.underline, .wide] : look == .moreSteps ? .more : []
        b.add(words, StyleKey(font: FontKey(size: size), color: look == .earlier ? .secondary : .accent, para: para), link: ReaderAction.toggle(key).link, deco: deco)
        b.add("\n", StyleKey(font: small, para: para), deco: look == .moreSteps ? .more : [])
    }

    static func blocks(_ blocks: [Block], into b: inout TurnTextBuilder, look: Look = .reply) {
        let wasReply = b.reply
        b.reply = look.reply
        defer { b.reply = wasReply }
        for (n, wrapped) in blocks.enumerated() {
            var block = wrapped
            var ends = false
            let outer = b.deco
            defer { b.deco = outer }
            if case .quoted(let inner, let goesOn) = wrapped {
                block = inner
                ends = !goesOn || n + 1 == blocks.count
                b.deco.insert(.quote)
                // A code box closes the quote on its code, not on the line with Copy above it.
                if ends { if case .code(_, _) = inner {} else { b.deco.insert(.last) } }
            }
            switch block {
            case .paragraph(let inl):
                // Paragraphs of one quote stay one TextKit paragraph, so the rule at their left is one line.
                var goesOn = false
                if b.deco.contains(.quote), !ends, case .quoted(.paragraph(_), _) = blocks[n + 1] { goesOn = true }
                let s = p(after: 8, measure: Self.measure, line: look.line)
                inline(b.deco.contains(.quote) ? oneParagraph(inl) : inl, font: look.font, color: look.color, para: s, into: &b)
                b.add(goesOn ? "\u{2028}\u{2028}" : "\n", StyleKey(font: look.font, para: s))
            case .heading(_, let inl):
                // The page turns every heading of a reply into one small bold heading (`markdown.js`: h4, 15 px), whatever its level.
                let s = p(before: 6, after: 6, measure: Self.measure, line: look.line)
                inline(inl, font: FontKey(size: PageTokens.Size.heading, bold: true), color: look.color == .label ? .label : look.color, para: s, into: &b); b.add("\n", StyleKey(font: look.font, para: s))
            case .item(let depth, var marker, var inl):
                // A task list item ("- [x] done") as a box, not the brackets Foundation's parser leaves in the words.
                if let first = inl.first, first.text.hasPrefix("[x] ") || first.text.hasPrefix("[X] ") || first.text.hasPrefix("[ ] ") {
                    marker = first.text.hasPrefix("[ ]") ? "☐" : "☑"
                    inl[0].text = String(first.text.dropFirst(4))
                }
                inl = oneParagraph(inl)
                // The page's indent of 1.5 em a level, and the list's own space under its last item.
                let step = look.font.size * 1.5
                let x = Float(depth - 1) * step
                var lastItem = true
                if n + 1 < blocks.count {
                    switch blocks[n + 1] {
                    case .item(_, _, _), .quoted(.item(_, _, _), _): lastItem = false
                    default: break
                    }
                }
                let s = p(indent: x, head: x + step, after: look.font.size * (lastItem ? 0.55 : 0.25), tab: x + step, measure: Self.measure, line: look.line)
                b.add(marker + "\t", StyleKey(font: look.font, color: look.color, para: s))
                inline(inl, font: look.font, color: look.color, para: s, into: &b); b.add("\n", StyleKey(font: look.font, para: s))
            case .code(let language, var text):
                if text.hasSuffix("\n") { text.removeLast() }
                // The line with Copy, then the code as one paragraph (its lines are joined by the line separator, U+2028), so a triple click takes
                // all of it. `ReaderBoxFragment` draws the two as one box, with the language on its top edge.
                let head = p(indent: ContentLook.codePadX, before: 8, after: 0, tail: ContentLook.codePadX + 4)
                let headKey = StyleKey(font: FontKey(size: PageTokens.Size.button), color: .secondary, para: head, box: true)
                b.add("Copy", headKey, link: ReaderAction.copyCode.link, deco: .codeHead)
                b.add("\n", headKey, link: language.isEmpty ? nil : language, deco: language.isEmpty ? .codeHead : [.codeHead, .note])
                let para = p(indent: ContentLook.codePadX, after: 0, tail: ContentLook.codePadX)
                let code = StyleKey(font: FontKey(size: PageTokens.Size.pre, mono: true), para: para, box: true)
                let closing: Deco = ends ? .last : []
                b.add(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\u{2028}"), code, deco: closing)
                b.add("\n", code, deco: closing)
                if ends { b.deco = outer }
                b.add("\n", StyleKey(font: FontKey(size: 4), para: p(after: 8)))
            case .table(let header, let rows, let align):
                let s = p(before: 2, after: 10)
                b.add("\u{FFFC}", StyleKey(font: body, para: s), table: TableModel(header: header, rows: rows, align: align))
                b.add("\n", StyleKey(font: body, para: s))
            case .quoted:
                break  // unwrapped above
            case .rule:
                b.add(String(repeating: "─", count: 32) + "\n", StyleKey(font: small, color: .line, para: p(after: 8, measure: measure)))
            }
        }
    }

    /// A text that may be long (a reply, an agent's message): behind "Show full …" when it passes 90 words and `foldable`; `key` names its fold
    /// in the turn's open set, and an unfolded one can be folded again. A folded one is built whole and marked: the height it is cut at
    /// depends on the column's width (`TurnText.clipped`).
    static func foldable(_ parsed: [Block], words: Int, key: String, noun: String, open: Set<String>, foldable: Bool, look: Look, into b: inout TurnTextBuilder) {
        guard foldable, words > Clip.limitWords else { blocks(parsed, into: &b, look: look); return }
        if open.contains(key) {
            blocks(parsed, into: &b, look: look)
            foldLine("Show less", key: key, para: p(after: 10), into: &b)
            return
        }
        let outer = b.deco
        b.deco.insert(.clip)
        blocks(parsed, into: &b, look: look)
        b.deco = outer
        foldLine("Show full \(noun) (\(words) words)", key: key, para: p(after: 10), into: &b)
    }

    /// Your message, in its bubble (a wake-up's has none): whole up to 120 words, then clipped as a reply is, behind "Show all" (the page draws no
    /// fade on a message).
    static func message(of t: Turn, open: Set<String>, bubbled: Bool, into b: inout TurnTextBuilder) {
        // The space under each line of the message (each is a paragraph): in a bubble none, or a little over the files it names.
        let after: Float = !bubbled ? 10 : (hasFileChips(t.inputDocuments) ? 4 : 0)
        let words = Clip.words(t.message)
        guard words > Clip.messageLimit else {
            b.add(t.message + "\n", StyleKey(font: body, para: p(after: after)))
            return
        }
        let shown = open.contains("message")
        // A long message has its "Show …" line under it: the lines sit tight, and the space over the files is under that line.
        b.add(t.message + "\n", StyleKey(font: body, para: p(after: bubbled ? 0 : 10)), deco: shown ? [] : .clip)
        foldLine(shown ? "Show less" : "Show all (\(words) words)", key: "message", para: p(before: 2, after: after), into: &b)
    }

    // MARK: The agent's messages and tool steps

    static func plural(_ n: Int, _ word: String) -> String { StepsView.plural(n, word) }

    /// One step of an opened run, a row of the bordered list: its kind, one-line summary, lines and failure. The whole row is a link of the
    /// reader's own: a click opens the step's sheet.
    static func stepRow(_ s: TurnStep, index: Int, first: Bool, last: Bool, into b: inout TurnTextBuilder) {
        let pad = ContentLook.rowPadY
        // The space between two rows is the padding of both; above the first and under the last there is also space outside the list.
        // Under the last row: the row's padding and 8 to what follows, the page's space under its list.
        let para = p(indent: ContentLook.rowPadX, before: first ? pad + 4 : 0, after: last ? pad + 8 : 2 * pad,
                     tab: ContentLook.rowPadX + ContentLook.kindColumn, tail: ContentLook.rowPadX)
        var deco: Deco = .row
        if first { deco.insert(.first) }
        if last { deco.insert(.last) }
        if s.failed { deco.insert(.failed) }
        let link = ReaderAction.step(index).link
        func add(_ words: String, _ font: FontKey, _ color: ColorKey) { b.add(words, StyleKey(font: font, color: color, para: para), link: link, deco: deco) }
        let small = FontKey(size: PageTokens.Size.stepKind), bold = FontKey(size: PageTokens.Size.stepKind, bold: true)
        add(StepsView.label(s.kind) + "\t", bold, s.failed ? .open : .secondary)
        var text = s.summary.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        if text.count > 110 { text = String(text.prefix(109)) + "\u{2026}" }
        add(text, FontKey(size: PageTokens.Size.step), .label)
        let counted = !StepsView.counts(s).isEmpty
        // The space that puts the counts and "failed" at the right, whatever the width (`RowGap`).
        if counted || s.failed { b.add("\u{FFFC}", StyleKey(font: small, color: .secondary, para: para), link: link, deco: deco.union(.gap)) }
        if counted {
            add("+\(s.added)", bold, .ok)
            add(" ", small, .secondary)
            add("\u{2212}\(s.removed)", bold, .open)
        }
        if s.failed { add(counted ? "  failed" : "failed", bold, .open) }
        b.add("\n", StyleKey(font: TurnTextMaker.small, para: para), deco: deco)
    }

    static func run(_ block: StepsView.Block, _ t: Turn, open: Set<String>, into b: inout TurnTextBuilder) {
        guard let first = block.steps.first else { return }
        let key = "run:\(first)"
        let isOpen = open.contains(key)
        let sum = StepsView.summary(block.steps.map { t.steps[$0] })
        let para = p(before: 8, after: isOpen ? 4 : 8)
        let rowKey = StyleKey(font: FontKey(size: PageTokens.Size.stepsRow), color: .secondary, para: para)
        let link = ReaderAction.toggle(key).link
        // The chevron as text, never as an emoji (U+FE0E).
        b.add(isOpen ? "\u{25BC}\u{FE0E} " : "\u{25B6}\u{FE0E} ", StyleKey(font: FontKey(size: ContentLook.chevronSize), color: .secondary, para: para), link: link, deco: .wide)
        b.add(sum.parts.joined(separator: " · "), rowKey, link: link, deco: [.underline, .wide])
        if sum.failed > 0 {
            b.add(" · ", rowKey, link: link, deco: [.underline, .wide])
            b.add(sum.failedText, StyleKey(font: FontKey(size: PageTokens.Size.stepsRow, bold: true), color: .open, para: para), link: link, deco: .wide)
        }
        b.add("\n", StyleKey(font: small, para: para))
        guard isOpen else { return }
        let rows = StepsView.runRows(block, all: open.contains(key + ":all"))
        for (n, i) in rows.steps.enumerated() {
            stepRow(t.steps[i], index: i, first: n == 0, last: n == rows.steps.count - 1, into: &b)
        }
        if rows.hidden > 0 { foldLine("\(plural(rows.hidden, "more step"))", key: key + ":all", para: p(before: 7, after: 15), look: .moreSteps, into: &b) }
    }

    static func message(_ block: StepsView.Block, open: Set<String>, into b: inout TurnTextBuilder) {
        foldable(Markdown.blocks(block.text), words: Clip.words(block.text), key: "note:\(block.at)", noun: "message", open: open, foldable: true, look: .note, into: &b)
    }

    static func flow(_ t: Turn, open: Set<String>, into b: inout TurnTextBuilder) {
        guard !(t.steps.isEmpty && t.notes.isEmpty) else {
            // An older object kept the count of the calls and no rows.
            if t.tools > 0 { b.add(plural(t.tools, "tool step") + "\n", StyleKey(font: FontKey(size: PageTokens.Size.stepsRow), color: .secondary, para: p(before: 2, after: 6))) }
            return
        }
        let flow = StepsView.flow(steps: t.steps, notes: t.notes)
        func draw(_ blocks: [StepsView.Block]) {
            for block in blocks {
                if block.kind == .note { if !block.text.isEmpty { b.span(.notes) { message(block, open: open, into: &$0) } } } else { b.span(.steps) { run(block, t, open: open, into: &$0) } }
            }
        }
        if flow.earlierMessages > 0 {
            let isOpen = open.contains("earlier")
            foldLine(isOpen ? "Hide earlier messages" : "\(plural(flow.earlierMessages, "earlier message"))", key: "earlier", para: p(before: 2, after: 6), look: .earlier, into: &b)
            if isOpen { draw(flow.earlier) }
        }
        draw(flow.blocks)
    }

    // MARK: A turn

    /// The bubble a turn's message sits in, from the page's `.input.<source>`: purple for Firstmate, grey for another session and for a turn that continues with no message of its own, blue for you (and for an older object
    /// that kept no source). A wake-up has none: the page draws it as a row or a line and a card (`TurnText+Q6.swift`).
    static func bubbleKind(_ t: Turn) -> CardKind? {
        switch t.source {
        case "firstmate": return .mate
        case "peer", "continued": return .peer
        case "wake": return nil
        default: return .you
        }
    }

    /// The card a turn's reply and steps sit in: the one with the yellow edge while it needs you.
    static func replyKind(_ t: Turn) -> CardKind { t.needsYou ? .replyNeeds : .reply }

    /// The colour of the name on a turn's message line, as the page's `.input.<source> .who b`: blue for you, purple for Firstmate, the ink for anyone else (a peer,
    /// a wake-up).
    static func whoColor(_ t: Turn) -> ColorKey {
        switch bubbleKind(t) { case .you: return .accent; case .mate: return .mate; default: return .label }
    }

    /// The name on the message line (`inputBlock`): "You", "You ran /cmd" for a command (its first word), and the turn's label for Firstmate and for another session.
    static func whoName(_ t: Turn) -> String {
        guard t.source == "captain" else { return t.who }
        guard t.kind == "command" else { return "You" }
        let word = t.who.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return word.isEmpty ? "You" : "You ran " + word
    }

    /// A built turn's text as its words read: the spaces that set a button apart are one ordinary space (what a copy makes of them), and a chip's no-break padding is a space.
    /// For the checks, which read a turn's text through `ReaderController.turnText`.
    public static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "[\u{2002}\u{2003}\u{2009}]+", with: " ", options: .regularExpression).replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    // MARK: Pills

    /// The gap before a button or between two, made of the spaces whose width is a fixed part of the type size (an en space is half of it, an em space all of it, a thin
    /// space a fifth), so it is the same on every platform and a copy can turn it back into one ordinary space (`Mirror.normalize`). The page's `.who` is a flex row
    /// with a 6 px gap; a pill has a 1 px border and 9 px of padding on each side, which the canvas draws around the label: 6 + 10 before the first pill, 10 + 6 + 10
    /// between two. At 12 pt: two en spaces and two thin ones are 16.8, two em spaces and a thin one 26.4.
    static func gap(before pill: Bool, after pill2: Bool, para: ParaKey, flex: Bool = false, into b: inout TurnTextBuilder) {
        let spaces = pill ? "\u{2003}\u{2003}\u{2009}" : "\u{2002}\u{2002}\u{2009}\u{2009}"
        b.add(spaces, StyleKey(font: small, color: .secondary, para: para, flex: flex ? (pill ? FlexRole.pillGap : FlexRole.autoGap).rawValue : 0))
    }

    /// One button: the label as a link of the reader's own, in the pill's colour, marked so the canvas draws the capsule behind it. A label has no break inside
    /// ("Show again" never wraps in two).
    static func pill(_ button: TurnButtons.Link, para: ParaKey, flex: Bool = false, into b: inout TurnTextBuilder) {
        // A label of two words ("Show again", "Answer sheet") keeps its ordinary space, so Find and Copy read it as it is written; the capsule is drawn around the first line
        // of it if a column is so narrow that it breaks.
        b.add(button.label, StyleKey(font: FontKey(size: button.kind.size, bold: button.kind.bold), color: button.kind.color, para: para, pill: button.kind.rawValue, flex: flex ? FlexRole.item.rawValue : 0), link: button.link)
    }

    /// The buttons of a line, each after the gap the page leaves, each in the look its state has.
    static func pills(_ list: [TurnButtons.Link], para: ParaKey, flex: Bool = false, into b: inout TurnTextBuilder) {
        for (n, button) in list.enumerated() {
            gap(before: n > 0, after: true, para: para, flex: flex, into: &b)
            pill(button, para: para, flex: flex, into: &b)
        }
    }

    /// A run of a header line with its role (slice Q3b); a line outside a bubble or card has none.
    static func role(_ k: StyleKey, _ role: FlexRole, _ on: Bool) -> StyleKey {
        guard on else { return k }
        var m = k; m.flex = role.rawValue; return m
    }

    // MARK: Whole turns

    /// One turn in the page's structure (slice Q3): your message (who, time, a note when it was sent while busy, then Pin and Hide, then the words and the files it
    /// names) in a bubble, and the reply (tags, time, Queue, Pin, Hide, Reply, then the asks box, the words, the files, the agent's messages and steps) in a card, a
    /// yellow edge on it while it needs you. `open` names the parts shown in full (`reply`, `run:<n>`, `run:<n>:all`, `note:<n>`, `earlier`); with none the turn is in
    /// its folded form, which is the one the build cache keeps.
    static func make(_ t: Turn, blocks parsed: [Block]? = nil, open: Set<String> = [], buttons: [TurnButton] = TurnButtons.all) -> TurnText {
        makeParts(t, blocks: parsed, open: open, buttons: buttons).text
    }

    /// `make`, and where each part of the turn sits in its text (the message, the reply, each of the agent's messages, each run of steps), for the search's marks.
    static func makeParts(_ t: Turn, blocks parsed: [Block]? = nil, open: Set<String> = [], buttons offered: [TurnButton] = TurnButtons.all) -> (text: TurnText, spans: [PartSpan]) {
        // Another machine's turn takes only the buttons named for one, whatever the caller offers: every other button acts on this Mac.
        let buttons = t.machine == nil ? offered : offered.filter { FarRules.turnButtons.contains($0.name) }
        var b = TurnTextBuilder(uid: t.uid, hash: t.hash)
        b.paths = PathLinks.of(t)
        b.out.opened = !open.isEmpty
        // A wake-up, a repeated doorbell and a change of session are not a message in a bubble: the page draws a row, a line or a divider (slice Q6, `TurnText+Q6.swift`).
        // Hiding the reply leaves the line and takes the card away, so only a message and a reply that are both gone make a turn of the one thin line.
        let form = RowForm.of(t, open: open)
        if form == nil, let gone = hiddenTurn(t, open: open) { return (gone, []) }
        b.keyLinks = keyLinks(of: t)
        let parts = MarkParts(open)
        if let form { drawForm(form, t, open: open, into: &b) }
        // The message: a bubble. A hidden message is not drawn (the page leaves it out).
        if form == nil, !parts.messageGone {
            let bubble = bubbleKind(t)
            if let bubble { b.beginGroup(bubble) }
            let h = bubble == nil ? p(before: 20, after: 4) : p(after: 4)
            // Every run of the line has its role for the layout that follows the width (`HeaderFlex`); a wake-up's plain line has none.
            let on = bubble != nil
            b.add(whoName(t), role(StyleKey(font: FontKey(size: PageTokens.Size.who, bold: true), color: whoColor(t), para: h), .item, on))
            let when = Self.when(t.at)
            if !when.isEmpty { b.add("  ", role(StyleKey(font: small, color: .secondary, para: h), .gap, on)); b.add(when, role(StyleKey(font: small, color: .secondary, para: h), .item, on)) }
            if t.absorbed { b.add("  ", role(StyleKey(font: small, color: .secondary, para: h), .gap, on)); b.add("\u{00B7} sent while it was busy", role(StyleKey(font: small, color: .secondary, para: h), .item, on)) }
            pills(TurnButtons.messageButtons(t, open: open, from: buttons), para: h, flex: on, into: &b)
            b.add("\n", role(StyleKey(font: small, color: .secondary, para: h), .end, on))
            b.gate = parts.gate(.message)
            if !t.message.isEmpty { b.span(.input) { message(of: t, open: open, bubbled: bubble != nil, into: &$0) } }
            fileChips(t.inputDocuments, indent: 0, into: &b)  // slice D5: the files the message names
            b.endGroup()
        }
        // The reply: a card, when there is a reply or the agent did anything.
        b.gate = parts.gate(.reply)
        let hasFlow = t.tools > 0 || !t.steps.isEmpty || !t.notes.isEmpty
        let hasCard = (!t.reply.isEmpty || hasFlow) && (form?.card(t, open: open) ?? true)
        // A row, a line or a divider with no card under it is the whole turn: the reply it has is not drawn (a folded wake-up's words show only when its row is opened).
        if form != nil && !hasCard { return (b.out, b.spans) }
        if hasCard { b.beginGroup(replyKind(t), queued: open.contains("queued:reply")) }
        let replyWhen = Self.when(t.replyAt ?? t.at)
        let replyButtons = TurnButtons.replyButtons(t, open: open, from: buttons)
        var chips = hasCard ? TurnTags.chips(t) : []
        // Where a queued reply stands in its conversation's queue, before the time (the page's `queueChip`, "Queued · 2 of 5").
        if hasCard, let place = open.first(where: { $0.hasPrefix("queuepos:") }) {
            let parts = place.dropFirst("queuepos:".count).components(separatedBy: "of")
            if parts.count == 2, Int(parts[0]) != nil, Int(parts[1]) != nil { chips.append(TurnTags.Chip(text: "Queued \u{00B7} \(parts[0]) of \(parts[1])", kind: .typed, queue: true)) }
        }
        if hasCard, !chips.isEmpty || !replyWhen.isEmpty || !replyButtons.isEmpty {
            let rp = p(after: 6)
            for (n, chip) in chips.enumerated() {
                if n > 0 { b.add("  ", StyleKey(font: small, color: .secondary, para: rp, flex: FlexRole.gap.rawValue)) }
                b.add("\u{00A0}" + chip.text + "\u{00A0}", StyleKey(font: FontKey(size: PageTokens.Size.chip, bold: true), color: TurnTags.color(chip.kind), para: rp, tag: chip.kind, flex: (chip.queue ? FlexRole.fill : FlexRole.item).rawValue))
            }
            if !replyWhen.isEmpty {
                if !chips.isEmpty { b.add("  ", StyleKey(font: small, color: .secondary, para: rp, flex: FlexRole.gap.rawValue)) }
                b.add(replyWhen, StyleKey(font: small, color: .secondary, para: rp, flex: FlexRole.item.rawValue))
            }
            pills(replyButtons, para: rp, flex: true, into: &b)
            b.add("\n", StyleKey(font: small, color: .secondary, para: rp, flex: FlexRole.end.rawValue))
        }
        // C4: the asks box over a folded asking reply, with "Answer sheet" right under it; the reply folds like any other
        var boxed = false
        b.span(.reply) { b in boxed = reply(t, parsed: parsed, open: open, into: &b, afterBox: { sheetLink(t, open: open, buttons: buttons, into: &$0) }) }
        fileChips(t.documents, indent: 0, into: &b)  // slice D5: the files the reply names
        if !boxed { sheetLink(t, open: open, buttons: buttons, into: &b) }
        if t.stopped { b.add("Stopped before it finished.\n", StyleKey(font: small, color: .secondary, para: p(before: 2, after: 6))) }
        flow(t, open: open, into: &b)
        b.endGroup()
        return (b.out, b.spans)
    }

    /// "Answer sheet →" as a bordered button of its own, under the asks box (or under the reply's files): the page's `.btn.sheet`.
    static func sheetLink(_ t: Turn, open: Set<String>, buttons: [TurnButton], into b: inout TurnTextBuilder) {
        let links = TurnButtons.sheetButtons(t, open: open, from: buttons)
        guard let link = links.first else { return }
        // The button's border and padding hang left of its label: the paragraph starts that far in, so the box starts at the card's words.
        let para = p(indent: Float(CardLook.buttonPadX + CardLook.border), before: 6, after: 2)
        pill(link, para: para, into: &b)
        b.add("\n", StyleKey(font: small, color: .secondary, para: para))
    }
}

/// A built turn is handed between threads (built on all cores, cached, written to a file off the main thread). It is not changed after
/// it is built; its tables' measured layout is made and read on the main thread only (TableModel).
extension TurnText: @unchecked Sendable {}
