// The reader cards lab (slice Q3, ported from the spike's lab). It draws the native reader's real text view, offscreen, with the page's bubbles and
// cards (CardLook.swift), and writes pictures and figures. It launches no Conn, opens no window on the screen, binds no port and reads no real
// conversation: every word is made up (FakeReaderData).
//
//   reader-cards-lab OUTDIR SCENE...
//   scenes: look  select  find  fold  estimates  measure  all
//   env:    CARDS_TURNS=n (the long conversation, default 3009)
import AppKit
import Foundation

// MARK: Stage

@MainActor final class Backdrop: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) { PageTokens.color("wash").setFill(); dirty.fill() }
}

/// One reader in a window that is never shown: the controller's container inside a view that paints the page's background.
@MainActor final class Stage {
    let window: NSWindow
    let host = Backdrop()
    let c = ReaderController()
    let width: CGFloat, height: CGFloat

    init(width: CGFloat, height: CGFloat, dark: Bool) {
        self.width = width; self.height = height
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        c.container.frame = host.bounds
        c.container.autoresizingMask = [.width, .height]
        host.addSubview(c.container)
    }

    func show(_ turns: [TurnText]) { c.install(turns); c.settle() }

    @discardableResult func shot(_ path: String) -> Bool {
        c.settle(); c.settle()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}

// MARK: Made-up conversations

func exchange(_ id: String, _ n: Int, source: String, who: String = "You", input: String, reply: String, steps: Int = 0, _ extra: [String: Any] = [:]) -> [String: Any] {
    var d = FakeReaderData.exchange(id, n, at: 1_796_000_000 + Double(n) * 600, reply: reply, input: input, steps: steps)
    d["label"] = who; d["source"] = source
    d["narration"] = []
    d["verdict"] = "none"
    for (k, v) in extra { d[k] = v }
    return d
}

let fillerSentence = "The cache keeps the folded form of each turn, so a turn that is open is built again and never stored. "

func labExchanges(id: String) -> [[String: Any]] {
    var r = FakeReaderData.Rand(s: 3)
    let table = FakeReaderData.table(&r, cols: 4, rows: 3, mark: false)
    let long = String(repeating: fillerSentence, count: 12)
    return [
        exchange(id, 0, source: "captain", input: "Can you check why the checkout page is slow on first load?",
                 reply: "The first load is slow because the page asks for the cart three times before it draws.\n\n- The first call is the cart itself.\n- The second asks for prices again.\n- The third is a retry after a timeout.\n\nI would merge the first two."),
        exchange(id, 1, source: "firstmate", who: "Firstmate", input: "Please look at the layout change first.\n\nThen tell me what the cache needs, and keep the answer short.",
                 reply: "I changed the layout so the group is read once.\n\n```swift\nlet kind = CardCode.kind(code)\nlet m = CardLook.metrics(kind)\nreturn CGRect(x: m.marginLeft, y: top, width: width, height: bottom - top)\n```\n\nThe fragment then paints only its own slice.", steps: 3),
        exchange(id, 2, source: "peer", who: "fm-reviewer", input: "Review done: two findings, one of them about the table.", reply: "Both findings are in the table.\n\n" + table + "\nNothing else changed."),
        exchange(id, 3, source: "captain", input: "Which of the two do you want?",
                 reply: "Two ways to go, and I need your pick before I touch the build.\n\n1. Keep the cache as it is and add one byte to each style.\n2. Move the card marks into their own run list.\n\n" + long,
                 ["verdict": "needs-you", "ask_state": "open", "ask_lines": [0, 2, 3]]),
        exchange(id, 4, source: "captain", input: "Fine. Go on with the first, and say when the pictures are ready.", reply: "Going on with the first.\n\n" + long + "\n\nThe pictures come last."),
        exchange(id, 5, source: "wake", who: "Wake-up", input: "background command done", reply: "The background command finished with no change."),
        exchange(id, 6, source: "captain", input: "Show me the steps this time.", reply: "Here is what ran.", steps: 5, ["narration": ["Looking at the build first."]]),
        exchange(id, 7, source: "captain", input: "One more thing: a message with no reply yet, then another straight after it.", reply: ""),
        exchange(id, 8, source: "captain", input: "Are you there?", reply: "Yes. I am here and the last turn needs your word.", ["verdict": "needs-you", "ask_state": "open", "ask_lines": [0]]),
    ]
}

func decode(_ exchanges: [[String: Any]], id: String) throws -> LiveConversation {
    try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": id, "exchanges": exchanges]))
}

/// The 3,009-turn conversation the checks use (`FakeReaderData.exchanges`, tables left whole), with the sources the page tells apart given in a
/// pattern, since the fixture has none: nine in ten are yours, one in five Firstmate's, one in twenty a peer's, one in nine a wake-up.
func longExchanges(id: String, turns: Int) -> [[String: Any]] {
    var ex = FakeReaderData.tablesNeverFold(FakeReaderData.exchanges(id: id, turns: turns, seed: 7))
    for i in ex.indices {
        ex[i]["source"] = i % 9 == 0 ? "wake" : (i % 20 == 3 ? "peer" : (i % 5 == 1 ? "firstmate" : "captain"))
    }
    return ex
}

func build(_ conv: LiveConversation, cards: Bool, parallel: Bool = true) -> [TurnText] {
    return TurnBuild.build(conv.turns, cached: [:], parallel: parallel).0
}


// The card API exists only in a build of the reader that has the cards (build.sh defines CARDS then); the same lab also measures the flat reader of an older commit.
#if CARDS
extension ReaderController { var labCardRects: [CardRect] { cardCanvas?.cards ?? [] } }
func labPlacements() -> String { "\(ReaderController.cardPlacements) placements taking \(String(format: "%.0f", ReaderController.cardPlacementSeconds * 1000)) ms" }
#else
struct CardRect { var top: CGFloat = 0; var bottom: CGFloat = 0; var capTop = false; var capBottom = false }
extension ReaderController { var labCardRects: [CardRect] { [] } }
func labPlacements() -> String { "none (flat reader)" }
#endif

// MARK: Helpers

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

func cpuSeconds() -> Double {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
}

func now() -> Double { ProcessInfo.processInfo.systemUptime }

func load() -> String {
    var l = [Double](repeating: 0, count: 3)
    getloadavg(&l, 3)
    return String(format: "%.1f %.1f %.1f", l[0], l[1], l[2])
}

func f(_ x: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", x) }

nonisolated(unsafe) var results: [String] = []
func say(_ s: String) { print(s); results.append(s) }
func check(_ name: String, _ ok: Bool, _ detail: String = "") { say("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " - " + detail)") }

#if CARDS
enum CardLookStats { @MainActor static func reset() { ReaderController.cardPlacements = 0; ReaderController.cardPlacementSeconds = 0 } }
#else
enum CardLookStats { static func reset() {} }
#endif

/// The least of `runs` timings, in milliseconds (a busy Mac only ever makes a run slower).
func best(_ runs: Int = 3, _ body: () -> Void) -> Double {
    var least = Double.infinity
    for _ in 0..<runs { let t = now(); autoreleasepool { body() }; least = min(least, now() - t) }
    return least * 1000
}

/// One small conversation installed, laid out and drawn, then thrown away: the first TextKit layout of a process pays for fonts and caches.
@MainActor func warmUp(cards: Bool) {
    let id = "00000000-0000-4000-8000-0000000000q6"
    let conv = try! decode(longExchanges(id: id, turns: 80), id: id)
    let turns = build(conv, cards: cards)
    let st = Stage(width: 480, height: 760, dark: false)
    st.show(turns); st.c.scrollToBottom(); st.shot("/dev/null")
    for _ in 0..<5 { st.c.setScrollY(st.c.scrollY - 600); st.c.settle() }
}

// MARK: Setup

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: reader-cards-lab OUTDIR SCENE...  (look select find fold estimates measure all)"); exit(2) }
let out = args[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
var scenes = Array(args[2...])
if scenes == ["all"] { scenes = ["look", "select", "find", "fold", "long", "estimates", "measure"] }   // "pair" and "pills" are asked for by name
enum LabMode { case canvas, fragment }
let mode = LabMode.canvas
let tag = "cards"
let longTurns = Int(ProcessInfo.processInfo.environment["CARDS_TURNS"] ?? "") ?? 3009
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
say("lab: mode \(tag), scenes \(scenes.joined(separator: " ")), load \(load())")

let labID = "00000000-0000-4000-8000-0000000000q3"
let labConv = try decode(labExchanges(id: labID), id: labID)

MainActor.assumeIsolated {

// MARK: look: the lab conversation, with and without cards, at 480 and 300 pt, light and dark

if scenes.contains("look") {
    for cards in [true] {
        for width in [480.0, 300.0] {
            for dark in [false, true] {
                let turns = build(labConv, cards: cards)
                let st = Stage(width: width, height: width == 480 ? 1500 : 1900, dark: dark)
                st.show(turns)
                st.c.scrollToTurn(uid: labConv.turns[0].uid)
                st.c.settle()
                let name = "look-\(cards ? tag : "flat")-\(Int(width))-\(dark ? "dark" : "light").png"
                check("picture \(name)", st.shot("\(out)/\(name)"))
                if cards, !dark {
                    // A window tall enough for the whole conversation, so every group is laid out.
                    let tall = Stage(width: width, height: 5000, dark: false)
                    tall.show(turns); tall.c.settle()
                    let n = tall.c.labCardRects.count
                    // Bubbles: turns 0 to 4 and 6 to 8 have one (the wake-up has none): 8. Cards: turns 0 to 6 and 8 have a reply or steps: 8.
                    check("canvas holds one rectangle for each bubble and card of the lab conversation (\(Int(width)) pt)", n == 16, "rectangles \(n)")
                }
            }
        }
    }
}


#if CARDS
// MARK: pills: where a header line's items lie (a probe for the capsules' spacing)

if scenes.contains("pills") {
    let st = Stage(width: 480, height: 800, dark: false)
    st.show(build(labConv, cards: true))
    st.c.scrollToTurn(uid: labConv.turns[0].uid); st.c.settle()
    let ns = st.c.storage.string as NSString
    let pin = ns.range(of: "Pin")
    for r in [NSRange(location: pin.location - 3, length: 1), NSRange(location: pin.location - 2, length: 1), NSRange(location: pin.location - 1, length: 1), pin, NSRange(location: pin.location + 3, length: 1), NSRange(location: pin.location + 4, length: 4)] {
        guard let tr = st.c.textRange(r), let tlm = st.c.hostedTextView?.textLayoutManager else { continue }
        var rects: [CGRect] = []
        tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, fr, _, _ in rects.append(fr); return true }
        let kern = st.c.storage.attribute(.kern, at: r.location, effectiveRange: nil) ?? "nil"
        say("range \(r) '\(ns.substring(with: r).replacingOccurrences(of: "\u{00A0}", with: "_"))' kern \(kern): \(rects.map { "x \(f($0.minX))..\(f($0.maxX)) y \(f($0.minY)) h \(f($0.height))" })")
    }
}
#endif

// MARK: pair: the made-up "Palette and type" conversation (the one the page's stand-in draws from the same files), at the top, 480 and 300 pt, light and dark

if scenes.contains("pair") {
    let id = FakeReaderData.tokensSession
    let conv = try! decode(FakeReaderData.tokensExchanges(id: id), id: id)
    var turns = build(conv, cards: true)
    // PAIR_QUEUED=4,5: the replies of these turns are in the read-later queue (the chip "Queued · 1 of 2" and the filled Done), as the page shows a reply once Queue was pressed on it
    // (slice Q3b: the chip is what the page's 440 pt rule puts on a line of its own). Without it nothing is queued.
    let queued = (ProcessInfo.processInfo.environment["PAIR_QUEUED"] ?? "").split(separator: ",").compactMap { Int($0) }.filter { conv.turns.indices.contains($0) }
    for (n, i) in queued.enumerated() { turns[i] = TurnTextMaker.make(conv.turns[i], open: ["queued:reply", "queuepos:\(n + 1)of\(queued.count)"]) }
    // PAIR_DATA=<folder>: the conversation as files, for the page's stand-in (`tools/page-standin.py`), so both sides draw the same made-up words.
    if let data = ProcessInfo.processInfo.environment["PAIR_DATA"] {
        do { try FakeReaderData.write([FakeReaderData.tokensConversation()], to: URL(fileURLWithPath: data)); say("wrote the conversation's files to \(data)") } catch { say("FAIL  could not write the files: \(error)") }
    }
    // One picture a process (PAIR_WIDTH=480|300 PAIR_DARK=0|1): a second window in a process came out scrolled down by a screen or two.
    let env = ProcessInfo.processInfo.environment
    for width in (env["PAIR_WIDTH"].flatMap(Double.init).map { [$0] } ?? [480.0, 300.0]) {
        for dark in (env["PAIR_DARK"].map { [$0 == "1"] } ?? [false, true]) {
            let st = Stage(width: width, height: 1400, dark: dark)
            st.show(turns)
            // To the end and back: a window that has only been opened shows a turn's tail at its top until its text above has been laid out once.
            // PAIR_TURN=n starts the picture at turn n (the queued reply of slice Q3b's 440 pt rule is turn 4); the default is the conversation's top.
            let at = min(conv.turns.count - 1, max(0, Int(env["PAIR_TURN"] ?? "") ?? 0))
            st.c.scrollToBottom(); st.c.settle()
            st.c.scrollToTurn(uid: conv.turns[at].uid); st.c.settle()
            st.c.scrollToTurn(uid: conv.turns[at].uid); st.c.settle()
            check("the window is at the turn's top", abs((st.c.turnTop(uid: conv.turns[at].uid) ?? 99) - 8) < 2, "turn \(at) at \(st.c.turnTop(uid: conv.turns[at].uid) ?? -1) pt")
            let name = "pair-\(Int(width))-\(dark ? "dark" : "light")\(at == 0 ? "" : "-turn\(at)").png"
            check("picture \(name)", st.shot("\(out)/\(name)"))
        }
    }
}

#if CARDS
// MARK: headers: where every capsule of the "Palette and type" conversation lies, as lines of text (slice Q3b), and the same after a resize; for the table that sets them
// beside the page's own positions (`getBoundingClientRect` of each item of a `.who` line). Each line: the card's kind and its first turn, then the capsule's kind, its
// x from the card's content edge and its y from the card's top, in points.

if scenes.contains("headers") {
    let id = FakeReaderData.tokensSession
    let conv = try! decode(FakeReaderData.tokensExchanges(id: id), id: id)
    var turns = build(conv, cards: true)
    let queued = (ProcessInfo.processInfo.environment["PAIR_QUEUED"] ?? "").split(separator: ",").compactMap { Int($0) }.filter { conv.turns.indices.contains($0) }
    for (n, i) in queued.enumerated() { turns[i] = TurnTextMaker.make(conv.turns[i], open: ["queued:reply", "queuepos:\(n + 1)of\(queued.count)"]) }
    for width in [700.0, 480.0, 441.0, 440.0, 300.0] {
        let st = Stage(width: width, height: 4200, dark: false)
        st.show(turns)
        st.c.scrollToTurn(uid: conv.turns[0].uid); st.c.settle(); st.c.settle()
        say("-- width \(Int(width)): \(st.c.cardInfos.count) cards, \(st.c.pillInfos.count) capsules")
        for card in st.c.cardInfos {
            let padX: CGFloat = card.kind >= 4 ? 12 : 11, borderLeft: CGFloat = card.kind == 5 ? 4 : 1
            let left = card.x + borderLeft + padX
            let mine = st.c.pillInfos.filter { $0.kind < 5 && $0.rect.minY >= card.top - 1 && $0.rect.maxY <= card.bottom + 1 && $0.rect.minX >= card.x - 1 && $0.rect.maxX <= card.x + card.width + 1 }
            guard !mine.isEmpty else { continue }
            let rows = Dictionary(grouping: mine, by: { Int($0.rect.minY.rounded()) }).sorted { $0.key < $1.key }
            say("card kind \(card.kind) x \(f(card.x)) width \(f(card.width)) top \(f(card.top)): " + rows.map { r in "[" + r.value.sorted { $0.rect.minX < $1.rect.minX }.map { "\($0.kind)@\(f($0.rect.minX - left))..\(f($0.rect.maxX - left)) y\(f($0.rect.minY - card.top))" }.joined(separator: " ") + "]" }.joined(separator: " "))
        }
    }
}
#endif

// MARK: select: a selection across two cards, and Copy

if scenes.contains("select") {
    let turns = build(labConv, cards: true)
    for dark in [false, true] {
        let st = Stage(width: 480, height: 1500, dark: dark)
        st.show(turns)
        let ns = st.c.storage.string as NSString
        let a = ns.range(of: "so the group is read once")
        let second = ns.range(of: "Both findings are in the table")
        let third = ns.range(of: "Move the card marks", options: [], range: NSRange(location: second.location, length: ns.length - second.location))
        let sel = NSRange(location: a.location, length: third.location + 20 - a.location)
        st.c.selectedRange = sel
        if let tv = st.c.hostedTextView { tv.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor] }
        st.c.scrollToTurn(uid: labConv.turns[1].uid)
        check("select picture select-\(tag)-\(dark ? "dark" : "light").png", st.shot("\(out)/select-\(tag)-\(dark ? "dark" : "light").png"))
        let copied = st.c.copyText(sel)
        if !dark { try? copied.write(toFile: "\(out)/select-copy-\(tag).txt", atomically: true, encoding: .utf8) }
        check("copy of a selection across a reply card, a peer bubble and a reply card holds the words and nothing of the cards", copied.hasPrefix("so the group is read once") && copied.contains("Review done") && copied.contains("Both findings are in the table") && !copied.contains("\u{FFFC}"),
              "\(copied.count) characters, \(copied.components(separatedBy: "\n").count) lines")
    }
}

// MARK: find: highlights inside a card

if scenes.contains("find") {
    let turns = build(labConv, cards: true)
    for dark in [false, true] {
        let st = Stage(width: 480, height: 1500, dark: dark)
        st.show(turns)
        st.c.scrollToTurn(uid: labConv.turns[0].uid)
        let hits = st.c.search("cart")
        for (i, r) in hits.enumerated() { st.c.highlight(r, current: i == 1) }
        st.c.settle()
        check("find picture find-\(tag)-\(dark ? "dark" : "light").png (\(hits.count) matches, the second is current)", st.shot("\(out)/find-\(tag)-\(dark ? "dark" : "light").png") && hits.count >= 3)
    }
}

// MARK: fold: a long reply opens and closes in place, the card grows and shrinks

#if CARDS
if scenes.contains("fold") {
    let turns = build(labConv, cards: true)
    let st = Stage(width: 480, height: 1500, dark: false)
    st.show(turns)
    let idx = 4   // the long, folded reply
    let uid = labConv.turns[idx].uid
    st.c.scrollToTurn(uid: uid); st.c.settle()
    @MainActor func replyCard() -> CardRect? {
        // The reply card of turn idx: the first reply card at or below the turn's first line.
        guard mode == .canvas, let cv = st.c.cardCanvas, let start = st.c.turnStart(uid) else { return nil }
        let docY = st.c.y(ofOffset: start)
        return cv.cards.filter { ($0.kind == .reply || $0.kind == .replyNeeds) && cv.frame.minY + $0.top >= docY - 1 }.min { $0.top < $1.top }
    }
    let nextUID = labConv.turns[idx + 1].uid
    let before = replyCard()
    let nextBefore = (st.c.turnTop(uid: nextUID) ?? 0)
    st.shot("\(out)/fold-closed-\(tag).png")
    let len0 = st.c.length
    st.c.replaceTurn(at: idx, with: TurnTextMaker.make(labConv.turns[idx], open: ["reply"]))
    st.c.settle()
    let opened = replyCard()
    let nextOpen = (st.c.turnTop(uid: nextUID) ?? 0)
    st.shot("\(out)/fold-open-\(tag).png")
    let len1 = st.c.length
    st.c.replaceTurn(at: idx, with: TurnTextMaker.make(labConv.turns[idx], open: []))
    st.c.settle()
    let closed = replyCard()
    let nextClosed = (st.c.turnTop(uid: nextUID) ?? 0)
    st.shot("\(out)/fold-closed-again-\(tag).png")
    check("fold opens in place: the text grew and the next turn moved down by as much as the card grew", len1 > len0 && nextOpen > nextBefore, "text \(len0) to \(len1) chars, next turn \(f(nextBefore, 0)) to \(f(nextOpen, 0)) pt")
    if let b = before, let o = opened, let c = closed {
        let grow = (o.bottom - o.top) - (b.bottom - b.top)
        check("the card is taller open than folded, and shrinks back to the same height when folded again", grow > 20 && abs((c.bottom - c.top) - (b.bottom - b.top)) < 0.5,
              "folded \(f(b.bottom - b.top)) pt, open \(f(o.bottom - o.top)) pt, folded again \(f(c.bottom - c.top)) pt; next turn moved \(f(nextOpen - nextBefore)) pt, back to \(f(nextClosed - nextBefore)) pt off")
        check("the card's growth equals the next turn's move", abs(grow - (nextOpen - nextBefore)) < 1.5, "card +\(f(grow)) pt, next turn +\(f(nextOpen - nextBefore)) pt")
    }
}
#endif

// MARK: long: the 3,009-turn conversation, at the end and after a jump to the middle

if scenes.contains("long") {
    let id = "00000000-0000-4000-8000-0000000000q7"
    let conv = try! decode(longExchanges(id: id, turns: longTurns), id: id)
    let all = build(conv, cards: true)
    for dark in [false, true] {
        let st = Stage(width: 480, height: 1100, dark: dark)
        st.show(all)
        st.c.scrollToBottom(); st.c.settle()
        let k = dark ? "dark" : "light"
        check("long conversation at the end, \(k)", st.shot("\(out)/long-end-\(tag)-\(k).png"))
        let atEnd = st.c.labCardRects.count
        st.c.scrollToTurn(uid: conv.turns[longTurns / 2].uid); st.c.settle()
        check("long conversation after a jump to turn \(longTurns / 2), \(k)", st.shot("\(out)/long-middle-\(tag)-\(k).png"))
        let mid = st.c.labCardRects
        check("[\(k)] rectangles in view after the jump and at the end", (mode == .fragment || (atEnd >= 4 && mid.count >= 4)), "at the end \(atEnd), after the jump \(mid.count) (\(mid.filter { $0.capTop }.count) with a top cap, \(mid.filter { !$0.capTop }.count) open at the top)")
    }
}

// MARK: estimates, measure (below)
@MainActor func estimates(cards: Bool) {
    let id = "00000000-0000-4000-8000-0000000000q4"
    let conv = try! decode(longExchanges(id: id, turns: longTurns), id: id)
    warmUp(cards: cards)
    let all = build(conv, cards: cards)
    let st = Stage(width: 480, height: 760, dark: false)
    let v = cards ? "cards" : "flat"
    // 1. As ReaderModel.paintNewest does: the newest 40 turns install, and the window goes to the end.
    let t0 = now()
    st.show(Array(all.suffix(40)))
    st.c.scrollToBottom(); st.c.settle()
    let firstPaint = now() - t0
    // 2. The reader scrolls up two windows in the newest turns, then every turn is installed in its place (the model keeps the window's anchor).
    st.c.setScrollY(st.c.scrollY - 1500); st.c.settle()
    let anchor = st.c.anchor()!
    let topBefore = st.c.turnTop(uid: anchor.uid) ?? .nan
    let t1 = now()
    let assembled = Assembler.assemble(all)
    let assembleMs = (now() - t1) * 1000
    let t2 = now()
    st.c.install(assembled, uids: all.map(\.uid), hashes: all.map(\.hash))
    st.c.restore(anchor); st.c.settle()
    let installMs = (now() - t2) * 1000
    let topAfter = st.c.turnTop(uid: anchor.uid) ?? .nan
    say("estimates[\(v)]: first paint of the newest 40 turns \(f(firstPaint * 1000)) ms; assemble \(all.count) turns \(f(assembleMs)) ms; install, restore the anchor and settle \(f(installMs)) ms; the anchor turn sat \(f(topBefore, 1)) pt from the window's top and now sits \(f(topAfter, 1)) pt (error \(f(abs(topAfter - topBefore), 2)) pt); document \(f(st.c.documentHeight, 0)) pt")
    check("[\(v)] the window's anchor is put back within 2 pt after the whole conversation is installed", abs(topAfter - topBefore) < 2)
    // 3. A sweep upward through unlaid text, 150 steps of 700 pt from the end. Two figures for each step. How far the turn at the top of the window
    // moved in the document when what lies above it was laid out (the estimate's error). And where that turn is in the window against where the
    // scroll should have put it (the jump a reader would see).
    st.c.scrollToBottom(); st.c.settle()
    let docAtStart = st.c.documentHeight
    var docMoveSum = 0.0, docMoveWorst = 0.0, seenSum = 0.0, seenWorst = 0.0, seenBad = 0, steps = 0
    for _ in 0..<150 {
        guard let a = st.c.anchor(), let start = st.c.turnStart(a.uid) else { break }
        let yBefore = st.c.y(ofOffset: start)
        let topBefore = yBefore - st.c.scrollY
        st.c.setScrollY(st.c.scrollY - 700); st.c.settle()
        let yAfter = st.c.y(ofOffset: start)
        let topAfter = yAfter - st.c.scrollY
        docMoveSum += abs(yAfter - yBefore); docMoveWorst = max(docMoveWorst, abs(yAfter - yBefore))
        let seen = abs(topAfter - (topBefore + 700))
        seenSum += seen; seenWorst = max(seenWorst, seen); if seen > 2 { seenBad += 1 }
        steps += 1
    }
    say("estimates[\(v)]: 150 steps up of 700 pt from the end: the document estimate went from \(f(docAtStart, 0)) to \(f(st.c.documentHeight, 0)) pt; the turn at the window's top moved \(f(docMoveSum / Double(max(1, steps)), 1)) pt on average and \(f(docMoveWorst, 1)) pt at most in the document between layouts; against where the scroll should have put it: \(f(seenSum / Double(max(1, steps)), 1)) pt on average, \(f(seenWorst, 1)) pt at most, more than 2 pt off in \(seenBad) of \(steps) steps")
}

if scenes.contains("estimates") {
    estimates(cards: false)
    estimates(cards: true)
}

@MainActor func measure(cards: Bool, mode m: LabMode) {
    let id = "00000000-0000-4000-8000-0000000000q5"
    let conv = try! decode(longExchanges(id: id, turns: longTurns), id: id)
    let v = cards ? "cards-\(m == .fragment ? "fragment" : "canvas")" : "flat"
    let sweepLimit = Int(ProcessInfo.processInfo.environment["CARDS_SWEEP"] ?? "") ?? 20_000
    let loadStart = load()
    warmUp(cards: cards)
    let mem0 = footprintMB()
    // The text: built on all cores, then put in a storage. The least of three runs each (cpu is the first run's).
    var all: [TurnText] = []
    let cb = cpuSeconds()
    let buildMs = best { all = build(conv, cards: cards) }
    let buildCPU = (cpuSeconds() - cb) / 3
    var assembled: Assembled! = nil
    let attrCache = AttributeCache()
    let assembleMs = best { assembled = Assembler.assemble(all, cache: attrCache) }
    let styleCount = all.reduce(0) { $0 + $1.styles.count }
    let cacheBytes = BuildCache.encode(all).count
    // First layout: a text view of its own is made, the whole text installed, the window put at the end and laid out (the least of three).
    var st: Stage! = nil
    var mem1 = 0.0
    var runIndex = 0
    let firstMs = best {
        st = nil
        st = Stage(width: 480, height: 760, dark: false)
        st.c.install(assembled, uids: all.map(\.uid), hashes: all.map(\.hash))
        st.c.scrollToBottom(); st.c.settle()
        if runIndex == 0 { mem1 = footprintMB() }
        runIndex += 1
    }
    // A scroll through the conversation from the end, a window at a time, each step laid out and drawn.
    CardLookStats.reset()
    let ts = now(); let cs = cpuSeconds()
    var steps = 0
    let viewport = st.c.viewportHeight
    var peak = mem1
    while st.c.scrollY > 1 && steps < sweepLimit {
        autoreleasepool {
            st.c.setScrollY(st.c.scrollY - viewport * 0.9); st.c.settle()
            if let rep = st.host.bitmapImageRepForCachingDisplay(in: st.host.bounds) { st.host.cacheDisplay(in: st.host.bounds, to: rep) }
        }
        steps += 1
        if steps % 200 == 0 { peak = max(peak, footprintMB()) }
    }
    let sweepMs = (now() - ts) * 1000, sweepCPU = cpuSeconds() - cs
    peak = max(peak, footprintMB())
    let mem2 = footprintMB()
    let reach = st.c.scrollY
    say("measure[\(v)] \(all.count) turns, \(assembled.text.length) chars, \(assembled.runs) runs, \(attrCache.count) distinct attribute sets, \(styleCount) style keys over the turns, build cache file \(cacheBytes / 1024) KB: build (best of 3) \(f(buildMs, 0)) ms (cpu \(f(buildCPU, 2)) s), assemble (best of 3) \(f(assembleMs, 0)) ms; install + scroll to end + first layout (best of 3) \(f(firstMs, 0)) ms; sweep of \(steps) windows from the end up to y=\(f(reach, 0)) (layout + draw each) \(f(sweepMs / 1000, 1)) s = \(f(sweepMs / Double(max(1, steps)), 2)) ms a window (cpu \(f(sweepCPU, 1)) s); memory \(f(mem0, 0)) MB before, \(f(mem1, 0)) after the first layout, peak \(f(peak, 0)), \(f(mem2, 0)) after the sweep; document \(f(st.c.documentHeight, 0)) pt; card placements: \(labPlacements()); load \(loadStart) then \(load())")
}

if scenes.contains("measure") {
    // One variant a process (CARDS_VARIANT=flat|canvas|fragment), so each one's memory and warm-up start clean.
    switch ProcessInfo.processInfo.environment["CARDS_VARIANT"] ?? "flat" {
    case "canvas": measure(cards: true, mode: .canvas)
    case "fragment": measure(cards: true, mode: .fragment)
    default: measure(cards: false, mode: .canvas)
    }
}

}

try? results.joined(separator: "\n").write(toFile: "\(out)/results-\(scenes.joined(separator: "-"))-\(tag)\(ProcessInfo.processInfo.environment["CARDS_VARIANT"].map { "-" + $0 } ?? "").txt", atomically: true, encoding: .utf8)
say("done, load \(load())")
