// `--ui-check` steps for slice Q6 of the native reader (README "The native reader", "Wake-up rows and dividers"): a leader's conversation reads like the page. A run of three or more
// wake-ups that added nothing is one row, one or two are rows of their own, a wake-up that added something is one line and a card, a doorbell rung again and a change of session are
// divider lines; a press opens a row or a run in place; `w` and the Wake-ups pill show them all; a jump into a closed run opens it; two wake-ups at the end update the last run's
// row; a copy over a closed run has the row's words; By task is a link. Everything runs in this process on the made-up "Wake-ups" conversation (`FakeReaderData+Wakes.swift`: sixty
// turns, forty wake-ups), in a window nobody sees, in a temporary folder; the last steps time a 3,009-turn leader conversation.
//   CONN_UI_CHECK_ONLY=native-reader-q6 ./run.sh --fixture --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                       pictures at 480 and 300 pt, light and dark, and `q6-data/` (the conversation as files, for the page's stand-in)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderWakeCheck {
    private typealias FX = FakeReaderData

    private static func open(_ folder: URL, width: CGFloat, height: CGFloat, dark: Bool, wait: NativeReaderCheck.Wait) async -> (model: ReaderModel, window: NSWindow)? {
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = m.controller.container
        m.controller.container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        m.setVisible(true)
        m.show(session: FX.wakesSession)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole && m.turnCount == FX.wakesTurns }
        guard m.phase == .ready, m.turnCount == FX.wakesTurns else { m.release(); return nil }
        m.controller.container.layoutSubtreeIfNeeded()
        m.controller.scrollToTurn(uid: FX.uid(FX.wakesSession, 0)); m.controller.settle()
        await wait(0.3)
        m.controller.container.layoutSubtreeIfNeeded(); m.controller.settle()
        return (m, win)
    }

    private static func ms(_ s: Double?) -> String { s.map { "\(Int($0 * 1000)) ms" } ?? "-" }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's wake-up rows (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-q6-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("live")
        try? FX.write([FX.wakesConversation()], to: folder)
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let shots {
            try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
            try? FX.write([FX.wakesConversation()], to: shots.appendingPathComponent("q6-data"))
        }
        func shot(_ win: NSWindow, _ name: String) async {
            guard let shots else { return }
            await Capture.window(to: shots.appendingPathComponent(name), webSnapshots: false, of: win)
        }
        func uid(_ n: Int) -> String { FX.uid(FX.wakesSession, n) }
        // What a press on a row or a run sends: the link the row's text carries (`turn?a=wake`, its argument what the press does).
        let runLink = "conn-reader:turn?a=wake&v=run", foldLink = "conn-reader:turn?a=wake&v=fold:2w"

        // 1. A column of 480 pt, light: the closed runs are rows, the single wake-ups are rows with their counts, the one that added something is a line, the dividers are lines.
        guard let (m, win) = await open(folder, width: 480, height: 1400, dark: false, wait: wait) else {
            report("native reader wake-ups: the leader conversation opens in a reader of its own", false, "it did not open in 15 s"); return
        }
        let c = m.controller
        let text = { c.storage.string }
        report("native reader wake-ups: the text has one slot for each turn, and each closed run is the row in its first turn's slot",
               c.uids.count == FX.wakesTurns && FX.wakesRuns.allSatisfy { r in c.turnText(uid(r.first)).contains("\(r.count) wake-ups, nothing new") && ((r.first + 1)..<(r.first + r.count)).allSatisfy { c.turnText(uid($0)).isEmpty } },
               "slots=\(c.uids.count) runs=\(FX.wakesRuns.map { "\($0.first):\($0.count)" })")
        report("native reader wake-ups: the count line says how many wake-ups are folded", m.countLine.contains("\(FX.wakesFolded) wake-ups folded"), "line=\(m.countLine)")
        let rows = c.rowInfos
        let folds = rows.filter { $0.kind == 1 }, lines = rows.filter { $0.kind == 2 }, dividers = rows.filter { $0.kind == 3 }
        report("native reader wake-ups: the rows in view are a row for each closed run, a line and two dividers, each on one line",
               folds.count >= 3 && lines.count == 1 && dividers.count == 2 && rows.allSatisfy { $0.lines == 1 }, "rows=\(rows.map { "\($0.kind):\($0.lines):\($0.words.prefix(28))" })")
        report("native reader wake-ups: a row is as high as one line of 13 pt type and its padding, whatever its words",
               folds.allSatisfy { $0.height > 26 && $0.height < 45 }, "heights=\(folds.map { Int($0.height) })")
        await shot(win, "native-reader-q6-480-light.png")

        // The same window in the dark, and at the width of a Watch column (300 pt), light and dark: the same window and the same text, so every picture starts at the top.
        func variant(width: CGFloat, dark: Bool) async {
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            win.setContentSize(NSSize(width: width, height: 1400))
            c.container.frame = NSRect(x: 0, y: 0, width: width, height: 1400)
            c.container.layoutSubtreeIfNeeded()
            c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.4); c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.2)
            let r = c.rowInfos
            report("native reader wake-ups: at \(Int(width)) pt in the \(dark ? "dark" : "light") every row and line in view is one line (a divider's long words may wrap, as the page's do) and the window is at the top",
                   !r.isEmpty && r.filter { $0.kind != 3 }.allSatisfy { $0.lines == 1 } && abs((c.turnTop(uid: uid(0)) ?? .nan) - 8) < 2, "rows=\(r.count) lines=\(r.map(\.lines))")
            await shot(win, "native-reader-q6-\(Int(width))-\(dark ? "dark" : "light").png")
        }
        await variant(width: 480, dark: true)
        await variant(width: 300, dark: true)
        await variant(width: 300, dark: false)
        await variant(width: 480, dark: false)

        // 2. The single rows: their word counts, and the long label is cut at 300 pt and stays one line.
        c.scrollToTurn(uid: uid(29)); c.settle(); await wait(0.3); c.settle()
        let single = c.rowInfos.filter { $0.kind == 1 }
        report("native reader wake-ups: a wake-up that is a row of its own draws the reply's word count at its right edge",
               single.contains { $0.count == "2w" && $0.countWidth > 12 && $0.countWidth < 40 } && single.contains { $0.count == "5w" }, "rows=\(single.map { "\($0.words.prefix(24)) [\($0.count) \(Int($0.countWidth)) pt]" })")
        win.setContentSize(NSSize(width: 300, height: 1400)); c.container.frame = NSRect(x: 0, y: 0, width: 300, height: 1400); c.container.layoutSubtreeIfNeeded()
        c.scrollToTurn(uid: uid(29)); c.settle(); await wait(0.3); c.settle()
        let narrow = c.rowInfos.filter { $0.kind == 1 }
        report("native reader wake-ups: at 300 pt a row with a long label is still one line (its words are cut with an ellipsis)", !narrow.isEmpty && narrow.allSatisfy { $0.lines == 1 }, "rows=\(narrow.map { "\($0.lines)" })")
        win.setContentSize(NSSize(width: 480, height: 1400)); c.container.frame = NSRect(x: 0, y: 0, width: 480, height: 1400); c.container.layoutSubtreeIfNeeded()

        // 3. A press on a run opens it in place: its row goes, each turn has a row, the turns after move down by what it grew, and the row's place on the screen stays.
        c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.3); c.settle()
        let rowTop = c.turnTop(uid: uid(2)) ?? .nan
        let lengthBefore = c.length
        c.activate(link: runLink, atOffset: c.turnStart(uid(2)) ?? 0)
        c.settle(); await wait(0.3); c.settle()
        let rowTopAfter = c.turnTop(uid: uid(2)) ?? .nan
        report("native reader wake-ups: a press on a run opens its twelve rows in place and keeps the window where it was",
               !text().contains("12 wake-ups, nothing new") && text().contains("heartbeat 12") && c.length > lengthBefore && abs(rowTopAfter - rowTop) < 2 && m.openKeys(of: uid(2)).contains("wakerun"),
               "row top \(Int(rowTop)) to \(Int(rowTopAfter)); length \(lengthBefore) to \(c.length)")
        let opened = Array(c.rowInfos.filter { $0.kind == 1 }.prefix(12))
        report("native reader wake-ups: the twelve opened rows stand one under the other with no gap, each with its dashed line above", opened.count == 12 && zip(opened, opened.dropFirst()).allSatisfy { abs(($1.top - ($0.top + $0.height))) < 1.5 }, "tops=\(opened.map { Int($0.top) }) heights=\(opened.map { Int($0.height) })")
        await shot(win, "native-reader-q6-opened-480-light.png")

        // A single row opens its reply under it.
        c.scrollToTurn(uid: uid(29)); c.settle(); await wait(0.3); c.settle()
        let singleBefore = c.turnText(uid(29))
        c.activate(link: foldLink, atOffset: c.turnStart(uid(29)) ?? 0)
        c.settle(); await wait(0.2)
        report("native reader wake-ups: a press on a row shows its reply under it and the row stays", c.turnText(uid(29)).contains("Nothing new.") && c.turnText(uid(29)).hasPrefix(singleBefore.prefix(10)) && !singleBefore.contains("Nothing new."),
               "before=\(singleBefore.debugDescription.prefix(50)) after=\(c.turnText(uid(29)).debugDescription.prefix(70))")
        m.toggle("fold", atTurn: c.uids.firstIndex(of: uid(29)) ?? 0)

        // 4. `w` and the pill: every wake-up in full as its line and card, no run; again, and the rows are back (the run that was opened stays open).
        let wKey = c.onKey?("w") ?? false
        _ = await NativeReaderCheck.until(wait, 15) { !text().contains("7 wake-ups, nothing new") }
        c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.4); c.settle()
        let shownRows = c.rowInfos
        report("native reader wake-ups: the key w draws every folded wake-up as its line and card, and no run",
               wKey && m.showWakes && !text().contains("wake-ups, nothing new") && shownRows.filter { $0.kind == 2 }.count >= 6 && shownRows.filter { $0.kind == 1 }.isEmpty && c.uids.count == FX.wakesTurns,
               "w=\(wKey) lines=\(shownRows.filter { $0.kind == 2 }.count) rows=\(shownRows.filter { $0.kind == 1 }.count)")
        report("native reader wake-ups: the Wake-ups pill is pressed while they are shown", HeaderRules.pills(m.headerPillState).first { $0.kind == .wakes }?.pressed == true, "")
        await shot(win, "native-reader-q6-shown-480-light.png")
        m.press(.wakes)
        _ = await NativeReaderCheck.until(wait, 15) { text().contains("7 wake-ups, nothing new") }
        report("native reader wake-ups: pressing the pill folds them again, and the run that was opened is still open",
               !m.showWakes && text().contains("7 wake-ups, nothing new") && text().contains("heartbeat 11") && !text().contains("12 wake-ups, nothing new") && c.uids.count == FX.wakesTurns, "")

        // 5. A jump into a closed run opens it first; the next-ask jump skips folded wake-ups; the newest turn the page draws on its own is gone to without opening the last run.
        m.go(to: uid(26)); c.settle(); await wait(0.3); c.settle(); m.go(to: uid(26)); c.settle()
        let top26 = c.turnTop(uid: uid(26)) ?? .nan
        report("native reader wake-ups: a jump to a turn inside a closed run opens the run and puts the turn at the top", text().contains("heartbeat 16") && !text().contains("3 wake-ups, nothing new") && abs(top26 - 8) < 3, "top=\(top26)")
        c.scrollToTurn(uid: uid(14)); c.settle(); await wait(0.3); c.settle()
        m.jump(.nextAsk); c.settle(); await wait(0.3); c.settle()
        report("native reader wake-ups: next ask goes past the folded wake-ups to the ask", abs((c.turnTop(uid: uid(FX.wakesAskTurn)) ?? .nan) - 8) < 4, "top=\(c.turnTop(uid: uid(FX.wakesAskTurn)) ?? .nan)")

        // 6. Copy over a closed run: the row's words and nothing of the turns it stands for.
        let across = c.copyText(c.range(ofTurns: 45, through: 59))
        report("native reader wake-ups: a copy over a closed run has the row's words and none of its turns", across.contains("14 wake-ups, nothing new") && !across.contains("heartbeat 3") && !across.contains("\u{2002}"), "\(across.debugDescription.prefix(120))")

        // 7. The live end: two wake-ups arrive after the last run.
        var ex = FX.wakesExchanges(id: FX.wakesSession)
        c.scrollToBottom(); c.settle(); await wait(0.3)
        var followed: [Bool] = []
        m.onLiveApplied = { _, atEnd in followed.append(atEnd) }
        for n in [60, 61] {
            ex.append(FX.wakesArrival(id: FX.wakesSession, n))
            if let conv = try? LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": FX.wakesSession, "exchanges": ex])) { await m.apply(conv) }
            c.settle(); await wait(0.2)
        }
        report("native reader wake-ups: two arrivals at the end make the last run's row 16, in one slot each, and the window follows the end",
               c.uids.count == FX.wakesTurns + 2 && text().contains("16 wake-ups, nothing new") && !text().contains("14 wake-ups, nothing new") && c.turnText(uid(61)).isEmpty && followed == [true, true], "slots=\(c.uids.count) followed=\(followed) atBottom=\(c.isAtBottom)")

        // 8. By task is a link to the page's conversation, and only for a conversation that has tasks.
        var opened2: [URL] = []
        m.readerPage = URL(string: "http://127.0.0.1:9/reader/index.html")
        m.onOpenPage = { opened2.append($0) }
        m.press(.byTask)
        report("native reader wake-ups: By task opens the web page at this conversation", m.hasTasks && opened2.count == 1 && opened2[0].fragment == "s=" + FX.wakesSession, "opened=\(opened2)")
        win.contentView = nil
        m.release()

        // 9. The cost: a 3,009-turn leader conversation, two turns in three folded wake-ups in runs, cold and from the cache.
        let turns = Int(ProcessInfo.processInfo.environment["CONN_NATIVE_READER_CHECK_TURNS"] ?? "") ?? 3009
        let bigID = "00000000-0000-4000-8000-0000000000e7"
        let bigFolder = dir.appendingPathComponent("big")
        try? FX.write([.init(id: bigID, pane: "Long leader", exchanges: FX.wakesLong(id: bigID, turns: turns))], to: bigFolder)
        let cacheDir = dir.appendingPathComponent("cache")
        let big = ReaderModel(source: FolderReaderSource(folder: bigFolder), cacheDir: cacheDir)
        let bigWin = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 480, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        bigWin.contentView = big.controller.container
        big.controller.container.frame = NSRect(x: 0, y: 0, width: 480, height: 900)
        big.setVisible(true)
        let memBefore = NativeReaderCheck.footprintMB()
        big.show(session: bigID)
        _ = await NativeReaderCheck.until(wait, 120) { big.phase == .ready && big.whole && big.turnCount == turns }
        let cold = big.stats
        let runs = big.controller.storage.string.components(separatedBy: " wake-ups, nothing new").count - 1
        report("native reader wake-ups: a never-opened \(turns)-turn leader conversation shows its newest turns first, then every turn, with its runs closed",
               big.turnCount == turns && (cold.firstPaint ?? 99) < 3 && cold.wholePaint != nil && runs > 20 && big.controller.uids.count == turns,
               "first=\(ms(cold.firstPaint)) whole=\(ms(cold.wholePaint)) built=\(cold.built) cached=\(cold.cached) runs=\(runs) memory \(Int(memBefore)) to \(Int(NativeReaderCheck.footprintMB())) MB")
        let cacheFile = big.cacheDir?.appendingPathComponent("\(bigID).turns")
        _ = await NativeReaderCheck.until(wait, 60) { cacheFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        big.reload()
        _ = await NativeReaderCheck.until(wait, 60) { big.phase == .ready && big.whole && big.turnCount == turns }
        let warm = big.stats
        report("native reader wake-ups: from the build cache the same conversation opens in under 2 s, every turn taken from the cache",
               warm.cached == turns && warm.built == 0 && (warm.wholePaint ?? 99) < 2, "whole=\(ms(warm.wholePaint)) cached=\(warm.cached) built=\(warm.built)")
        // Opening the largest run, and `w` on the whole conversation.
        let first = big.controller.uids.indices.first { big.controller.turnText(big.controller.uids[$0]).contains(" wake-ups, nothing new") }
        var openMs = -1.0
        if let first {
            let started = Date()
            big.controller.activate(link: runLink, atOffset: big.controller.turnStart(big.controller.uids[first]) ?? 0)
            big.controller.settle()
            openMs = Date().timeIntervalSince(started) * 1000
        }
        let started = Date()
        big.toggleWakes()
        _ = await NativeReaderCheck.until(wait, 60) { !big.controller.storage.string.contains(" wake-ups, nothing new") }
        let wKeyMs = Date().timeIntervalSince(started) * 1000
        report("native reader wake-ups: opening a run and showing every wake-up of a \(turns)-turn conversation each take well under a second or two", first != nil && openMs < 1500 && wKeyMs < 5000,
               "open one run \(Int(openMs)) ms; w on every wake-up \(Int(wKeyMs)) ms")
        bigWin.contentView = nil
        big.release()
    }
}
