// `--ui-check` steps for slice Q3 of the native reader (README "The native reader", "The turn look"): your message is a bubble and each reply a card, drawn by one canvas
// under the text view's own views, in both appearances and at the widths of a column and a Watch column; a selection across two cards copies the words and nothing of the
// cards; a fold grows its card by what it moves the next turn; the buttons have their capsules. Everything runs in this process on the made-up "Palette and type"
// conversation (`FakeReaderData+Tokens.swift`: one turn from each source, each tag, a table, a code box, steps), in a window nobody sees, in a temporary folder.
//   CONN_UI_CHECK_ONLY=native-reader-q3 ./run.sh --fixture --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                       pictures at 480 and 300 pt, light and dark, and `q3-data/` (the conversation as files, for the page's stand-in)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderCardsCheck {
    private typealias FX = FakeReaderData

    private static func open(_ folder: URL, width: CGFloat, height: CGFloat, dark: Bool, wait: NativeReaderCheck.Wait) async -> (model: ReaderModel, window: NSWindow)? {
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = m.controller.container
        m.controller.container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        m.setVisible(true)
        m.show(session: FX.tokensSession)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole && m.turnCount == 6 }
        guard m.phase == .ready, m.turnCount == 6 else { m.release(); return nil }
        m.controller.container.layoutSubtreeIfNeeded()
        m.controller.scrollToTurn(uid: FX.uid(FX.tokensSession, 0)); m.controller.settle()
        await wait(0.3)
        m.controller.container.layoutSubtreeIfNeeded(); m.controller.settle()
        return (m, win)
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's turn look (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-q3-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("live")
        try? FX.write([FX.tokensConversation()], to: folder)
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let shots {
            try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
            try? FX.write([FX.tokensConversation()], to: shots.appendingPathComponent("q3-data"))
        }
        func shot(_ win: NSWindow, _ name: String) async {
            guard let shots else { return }
            await Capture.window(to: shots.appendingPathComponent(name), webSnapshots: false, of: win)
        }
        func uid(_ n: Int) -> String { FX.uid(FX.tokensSession, n) }

        // 1. A column of 480 pt, light: the groups in view are the bubbles and cards of the turns in view.
        guard let (m, win) = await open(folder, width: 480, height: 1600, dark: false, wait: wait) else {
            report("native reader cards: the Palette and type conversation opens in a reader of its own", false, "it did not open in 15 s"); return
        }
        let c = m.controller
        let infos = c.cardInfos
        // Turn 0 (you, a reply that needs you), 1 (Firstmate, an answered ask), 2 (a peer, steps), 3 (a peer, no reply: a bubble alone), 4 and 5 (you): in a window this tall the
        // first four turns' groups are in view whatever the folds do: kinds you(1) reply-needs(5); mate(2) reply(4); peer(3) reply(4); peer(3). The window is 1,600 pt: slice Q8's
        // look (a folded reply's button and fade) makes two of the cards 24 and 87 pt taller, so the last of these began at 1,341 pt and no longer fits in 1,400.
        let kinds = infos.map(\.kind)
        report("native reader cards: the turns in view are drawn as a bubble each (blue, purple, grey) and a card each, with the yellow edge on the reply that needs you",
               kinds.starts(with: [1, 5, 2, 4, 3, 4, 3]) && infos.allSatisfy { $0.width > 300 && $0.width <= 680 }, "kinds=\(kinds) widths=\(infos.map { Int($0.width) })")
        let want = 480.0 - 24.0
        let wide = infos.filter { $0.kind == 4 || $0.kind == 5 }
        report("native reader cards: a card is the page's width at 480 pt (the column less its 12 pt side padding), and a bubble keeps its margin (2.2 rem on yours, 1.2 rem on the right of the others)",
               wide.allSatisfy { abs($0.x - 12) < 1.5 && abs($0.width - want) < 1.5 } && infos.first.map { abs($0.x - (12 + 35.2)) < 1.5 && abs($0.width - (want - 35.2)) < 1.5 } == true
                 && infos.first(where: { $0.kind == 2 }).map { abs($0.x - 12) < 1.5 && abs($0.width - (want - 19.2)) < 1.5 } == true,
               "x/width of the cards: \(wide.map { "\(Int($0.x))/\(Int($0.width))" })")
        let edge = infos.first { $0.kind == 5 }
        report("native reader cards: the top of the first bubble and every group's ends are capped, and the groups do not overlap",
               infos.first.map { $0.capTop } == true && zip(infos, infos.dropFirst()).allSatisfy { $0.bottom <= $1.top + 0.5 } && edge?.capTop == true,
               "tops=\(infos.map { Int($0.top) }) bottoms=\(infos.map { Int($0.bottom) })")
        let pills = c.pillInfos
        report("native reader cards: the buttons have their capsules, each inside its card or bubble, and Reply is the blue one",
               pills.count >= 8 && pills.allSatisfy { p in infos.contains { p.rect.minX >= $0.x - 1 && p.rect.maxX <= $0.x + $0.width + 1 && p.rect.minY >= $0.top - 1 && p.rect.maxY <= $0.bottom + 1 } } && pills.contains { $0.kind == 2 },
               "pills=\(pills.count) kinds=\(pills.map(\.kind))")
        await shot(win, "native-reader-q3-480-light.png")

        // The same window in the dark, and at the width of a Watch column (300 pt), light and dark: the same window and the same text, so every picture starts at the conversation's top
        // (a second window of a check opens at the place the first one was left).
        func variant(width: CGFloat, dark: Bool) async {
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            win.setContentSize(NSSize(width: width, height: 1600))
            c.container.frame = NSRect(x: 0, y: 0, width: width, height: 1600)
            c.container.layoutSubtreeIfNeeded()
            c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.4); c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.2)
            let i = c.cardInfos
            let top0 = c.turnTop(uid: uid(0)) ?? .nan
            report("native reader cards: at \(Int(width)) pt in the \(dark ? "dark" : "light") every card is inside the column with the page's side padding, and the window is at the conversation's top",
                   !i.isEmpty && i.allSatisfy { $0.x >= 11 && $0.x + $0.width <= width - 11 } && abs(top0 - 8) < 2,
                   "cards=\(i.count) x/width=\(i.map { "\(Int($0.x))/\(Int($0.width))" }) first turn at \(Int(top0)) pt")
            await shot(win, "native-reader-q3-\(Int(width))-\(dark ? "dark" : "light").png")
        }
        await variant(width: 480, dark: true)
        await variant(width: 300, dark: true)
        await variant(width: 300, dark: false)
        await variant(width: 480, dark: false)

        // 2. A selection across a bubble, a card and the next bubble (a peer's message, its reply, a second peer's message) copies the words and nothing of the cards, with no stray
        // spaces of the buttons' gaps.
        let text = c.storage.string as NSString
        let a = text.range(of: "From a peer session: the build is done")
        let b = text.range(of: "From a peer session: nothing new")
        if a.location != NSNotFound, b.location != NSNotFound {
            let sel = NSRange(location: a.location, length: b.location + b.length - a.location)
            c.selectedRange = sel
            let copied = c.copyText(sel)
            report("native reader cards: a selection across a bubble, a card and a bubble copies their words, with no attachment character and no button-gap spaces",
                   copied.hasPrefix("From a peer session: the build is done") && copied.contains("Checked with") && copied.contains("From a peer session: nothing new") && !copied.contains("\u{FFFC}") && !copied.contains("\u{2002}") && !copied.contains("\u{2003}") && !copied.contains("\u{2009}")
                     && !copied.contains("Show full") && !copied.contains("\n\n\n"),
                   "\(copied.count) characters, \(copied.components(separatedBy: "\n").count) lines: \(copied.debugDescription)")
            // The text a copy of everything holds does not start with the spacer paragraph's newline.
            let all = c.copyText(NSRange(location: 0, length: c.length))
            report("native reader cards: a copy of everything leaves out the text's one-point first paragraph", !all.hasPrefix("\n") && all.hasPrefix("You"), "starts \(all.prefix(12).debugDescription)")
            c.selectedRange = NSRange(location: 0, length: 0)
        } else { report("native reader cards: the words the selection step looks for are in the text", false, "a=\(a) b=\(b)") }

        // 3. Find inside a card: a match is in the text of a turn that has a card, and the viewport reaches it.
        let hits = c.search("paragraph")
        report("native reader cards: find finds words inside a card", hits.count >= 3, "hits=\(hits.count)")

        // 4. A fold opens in place: the card grows and the next turn moves down by as much.
        c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.2)
        func card(of n: Int) -> ReaderController.CardInfo? {
            guard let top = c.turnTop(uid: uid(n)) else { return nil }
            let y = top + c.scrollY
            return c.cardInfos.filter { ($0.kind == 4 || $0.kind == 5) && $0.top >= y - 1 }.min { $0.top < $1.top }
        }
        let before = card(of: 0), nextBefore = c.turnTop(uid: uid(1))
        let lengthBefore = c.length
        m.toggle("reply", atTurn: 0)
        c.settle(); await wait(0.3); c.settle()
        let opened = card(of: 0), nextOpen = c.turnTop(uid: uid(1))
        m.toggle("reply", atTurn: 0)
        c.settle(); await wait(0.3); c.settle()
        let closed = card(of: 0), nextClosed = c.turnTop(uid: uid(1))
        if let b0 = before, let o = opened, let cl = closed, let nb = nextBefore, let no = nextOpen, let nc = nextClosed {
            let grow = (o.bottom - o.top) - (b0.bottom - b0.top)
            report("native reader cards: opening a reply in place grows its card by what it moves the next turn, and folding it again gives both back",
                   c.length != lengthBefore || grow > 20, "card \(Int(b0.bottom - b0.top)) to \(Int(o.bottom - o.top)) to \(Int(cl.bottom - cl.top)) pt; the next turn \(Int(nb)) to \(Int(no)) to \(Int(nc))")
            report("native reader cards: the card's growth is the next turn's move, to the point",
                   grow > 20 && abs(grow - (no - nb)) < 1.5 && abs((cl.bottom - cl.top) - (b0.bottom - b0.top)) < 0.5 && abs(nc - nb) < 0.5, "grow \(grow) move \(no - nb)")
        } else { report("native reader cards: the fold step finds its card and the next turn", false, "before=\(String(describing: before)) opened=\(String(describing: opened)) closed=\(String(describing: closed))") }

        // 5. A table and a code box sit inside their card's words (turn 1 has both).
        c.scrollToTurn(uid: uid(1)); c.settle(); await wait(0.3); c.settle()
        let mate = c.cardInfos.first { $0.kind == 4 }
        report("native reader cards: a table is placed in a card and the card is the page's width", c.placedTables >= 1 && (mate.map { abs($0.x - 12) < 1.5 } ?? false), "tables=\(c.placedTables) card=\(String(describing: mate))")
        // The table starts at the card's words (13 pt in) and ends no further out than the words' right edge (13 pt in): the page scrolls a table inside the card's padding.
        let tableRects = c.placedTableRects
        report("native reader cards: a table stops at the words of its card, 13 pt in from each edge",
               !tableRects.isEmpty && mate.map { m in tableRects.allSatisfy { $0.minX >= m.x + 12.5 && $0.maxX <= m.x + m.width - 12.5 } } == true,
               "tables=\(tableRects.map { "\(Int($0.minX))...\(Int($0.maxX))" }) card=\(mate.map { "\(Int($0.x))...\(Int($0.x + $0.width))" } ?? "none")")

        // 6. The capsules are at the right edge of the line, as the page's are (slice Q3b), and a width change moves them with no new install: the line that holds the first capsule
        // ends with the last capsule's border on the card's content edge, and a capsule that wrapped starts the next line with its border on the content's left edge.
        func edges() -> (ok: Bool, detail: String) {
            var bad: [String] = [], rows = 0
            for card in c.cardInfos {
                let mine = c.pillInfos.filter { $0.kind < 5 && $0.rect.minY >= card.top - 1 && $0.rect.maxY <= card.bottom + 1 && $0.rect.minX >= card.x - 1 && $0.rect.maxX <= card.x + card.width + 1 }
                guard !mine.isEmpty else { continue }
                let padX: CGFloat = card.kind >= 4 ? 12 : 11, borderLeft: CGFloat = card.kind == 5 ? 4 : 1
                let right = card.x + card.width - 1 - padX, left = card.x + borderLeft + padX
                let byLine = Dictionary(grouping: mine, by: { Int($0.rect.minY.rounded()) }).sorted { $0.key < $1.key }.map { $0.value.sorted { $0.rect.minX < $1.rect.minX } }
                for (n, row) in byLine.enumerated() {
                    rows += 1
                    if n == 0, let last = row.last, abs(last.rect.maxX - right) > 1.5 { bad.append("kind \(card.kind) line 1 ends at \(Int(last.rect.maxX)), the edge is \(Int(right))") }
                    if n > 0, let first = row.first, abs(first.rect.minX - left) > 1.5 { bad.append("kind \(card.kind) line \(n + 1) starts at \(Int(first.rect.minX)), the edge is \(Int(left))") }
                }
            }
            return (bad.isEmpty && rows > 0, "\(rows) lines of capsules; \(bad.joined(separator: "; "))")
        }
        func resize(_ width: CGFloat) async {
            win.setContentSize(NSSize(width: width, height: 1400))
            c.container.frame = NSRect(x: 0, y: 0, width: width, height: 1400)
            c.container.layoutSubtreeIfNeeded(); c.settle(); await wait(0.3); c.container.layoutSubtreeIfNeeded(); c.settle()
        }
        c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.2)
        let atWide = edges()
        let firstAtWide = c.pillInfos.first { $0.kind < 5 }
        report("native reader cards: at 480 pt the capsules of every header line end at the card's content edge, and a capsule that wrapped starts its line at the content's left edge", atWide.ok, atWide.detail)
        // What the layout must not edit is the header lines' words. The whole text's length is no proof of that since slice Q8: a new column width has the folded texts cut again
        // (`ReaderModel.recut`), which replaces the text of a long turn, so the length can change with the width while no header line does.
        func headerWords() -> [String] {
            c.copyText(NSRange(location: 0, length: c.length)).components(separatedBy: "\n").filter { $0.contains("Queue Pin Hide Reply") || $0.hasSuffix(" Pin Hide") }
        }
        let lengthNow = c.length, wordsNow = headerWords()
        await resize(300)
        let atNarrow = edges()
        let firstAtNarrow = c.pillInfos.first { $0.kind < 5 }
        report("native reader cards: after the window became 300 pt wide (no new install) the capsules are at the new right edge, wrapped as the page's are",
               atNarrow.ok && !wordsNow.isEmpty && headerWords() == wordsNow && (firstAtNarrow.map { $0.rect.maxX < (firstAtWide?.rect.maxX ?? 0) - 100 } ?? false),
               "\(atNarrow.detail); first capsule ends \(Int(firstAtWide?.rect.maxX ?? 0)) then \(Int(firstAtNarrow?.rect.maxX ?? 0)); \(wordsNow.count) header lines unchanged: \(headerWords() == wordsNow); text length \(lengthNow) then \(c.length)")
        await resize(480)
        let atBack = edges()
        let firstAtBack = c.pillInfos.first { $0.kind < 5 }
        report("native reader cards: back at 480 pt the capsules are where they were", atBack.ok && abs((firstAtBack?.rect.maxX ?? 0) - (firstAtWide?.rect.maxX ?? -1)) < 0.5, "\(atBack.detail); first capsule ends \(Int(firstAtBack?.rect.maxX ?? 0)), it was \(Int(firstAtWide?.rect.maxX ?? 0))")
        // A copy of the header lines reads the page's words with one space between them, whatever width the lines were laid out for (the layout never edits the text).
        await resize(300)
        let heads = c.copyText(NSRange(location: 0, length: c.length))
        // A copy of everything also holds a table as tab-separated rows: only the header lines are asked to have no tab.
        let headerLines = heads.components(separatedBy: "\n").filter { $0.contains("Queue Pin Hide Reply") || $0.hasSuffix(" Pin Hide") }
        report("native reader cards: a copy of the lines laid out for 300 pt has the buttons' words with single spaces and no tab, no zero-width space and no extra line",
               headerLines.count >= 4 && headerLines.allSatisfy { !$0.contains("\t") } && !heads.contains("\u{200B}") && !heads.contains("\u{2028}"), "\(headerLines.count) header lines: \(headerLines.prefix(3).map { $0.debugDescription })")
        // A selection across a header line copies its words with single spaces (the laid-out copy is never what a selection reads).
        let storageText = c.storage.string as NSString
        let queueWord = storageText.range(of: "Queue")
        if queueWord.location != NSNotFound {
            let replyWord = storageText.range(of: "Reply", options: [], range: NSRange(location: queueWord.location, length: storageText.length - queueWord.location))
            let sel = NSRange(location: queueWord.location, length: NSMaxRange(replyWord) - queueWord.location)
            c.selectedRange = sel
            let got = c.copyText(sel)
            c.selectedRange = NSRange(location: 0, length: 0)
            report("native reader cards: a selection across the capsules of a header line copies their words with single spaces", replyWord.location != NSNotFound && got == "Queue Pin Hide Reply", "copied \(got.debugDescription)")
        } else { report("native reader cards: the capsules' words the selection step looks for are in the text", false, "no Queue") }

        // The page's 440 pt rule on the real text view: a queued reply's chip has a line of its own at a view 440 pt wide and does not at 441 (the container is the view less 24).
        m.toggle("queued:reply", atTurn: 4); m.toggle("queuepos:1of1", atTurn: 4)
        func firstCapsuleLine(_ n: Int) -> CGFloat? {
            guard let c4 = card(of: n) else { return nil }
            return c.pillInfos.filter { $0.kind < 5 && $0.rect.minY >= c4.top - 1 && $0.rect.maxY <= c4.bottom + 1 }.map { $0.rect.minY - c4.top }.min()
        }
        await resize(441); c.scrollToTurn(uid: uid(4)); c.settle(); await wait(0.3); c.settle()
        let at441 = firstCapsuleLine(4)
        await resize(440); c.scrollToTurn(uid: uid(4)); c.settle(); await wait(0.3); c.settle()
        let at440 = firstCapsuleLine(4)
        report("native reader cards: a queued reply's chip has a line of its own at 440 pt and not at 441 (the time and the capsules move down a line when it does)",
               at441 != nil && at440 != nil && (at440! - at441!) > 14, "the first capsule is \(at441.map { Int($0) } ?? -1) pt under the card's top at 441 and \(at440.map { Int($0) } ?? -1) at 440")
        m.toggle("queuepos:1of1", atTurn: 4); m.toggle("queued:reply", atTurn: 4)
        await resize(480)

        win.contentView = nil
        m.release()
    }
}
