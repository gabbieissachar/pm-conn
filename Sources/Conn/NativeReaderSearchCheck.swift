// `--ui-check` steps for slice Q5 part B of the native reader (README "The native reader", "Search"): the page's search panel across conversations. Everything runs in this process on
// two made-up conversations in a temporary folder (`FakeReaderData+Search.swift`), and for the last steps on the made-up wake-up conversation (`FakeReaderData+Wakes.swift`), in windows
// nobody sees; each reader has its own model, so the app's Reader column is never touched.
// A key is delivered to the text view as an event, the Cmd keys through the model's own handler (a check has no key window to press them in); a press on a button is the model's call.
//   CONN_UI_CHECK_ONLY=native-reader-search CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                                                     pictures at 480 and 300 pt, light and dark, and `search-data/` (the conversations as
//                                                                                                                         files, for the page's stand-in)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderSearchCheck {
    private typealias FX = FakeReaderData

    private static func open(_ folder: URL, session: String, width: CGFloat, height: CGFloat, dark: Bool, turns: Int, wait: NativeReaderCheck.Wait) async -> (model: ReaderModel, window: NSWindow)? {
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        m.setVisible(true)
        m.show(session: session)
        _ = await NativeReaderCheck.until(wait, 20) { m.phase == .ready && m.whole && m.session == session && m.turnCount == turns }
        guard m.phase == .ready, m.turnCount == turns else { m.release(); return nil }
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); await wait(0.2) }   // the header learns its width in the first pass and lays out again
        m.controller.settle()
        await m.search.waitUntilSettled()
        return (m, win)
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's search (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-search-\(getpid())")
        let live = dir.appendingPathComponent("live")
        try? FX.write(FX.searchConversations(), to: live)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let shots {
            try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
            try? FX.write(FX.searchConversations(), to: shots.appendingPathComponent("search-data"))
        }
        func shot(_ win: NSWindow, _ name: String) async {
            guard let shots else { return }
            await Capture.window(to: shots.appendingPathComponent(name), webSnapshots: false, of: win)
        }
        let A = FX.searchSessionA, B = FX.searchSessionB
        func ua(_ n: Int) -> String { FX.uid(A, n) }
        func ub(_ n: Int) -> String { FX.uid(B, n) }
        func until(_ timeout: Double, _ done: () -> Bool) async -> Double { await NativeReaderCheck.until(wait, timeout, done) }

        guard let (m, win) = await open(live, session: A, width: 480, height: 760, dark: false, turns: 8, wait: wait) else {
            report("native reader search: the made-up conversation opens in a reader of its own", false, "it did not open in 20 s"); return
        }
        defer { m.release() }
        let c = m.controller, s = m.search
        func key(_ ch: String, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            guard let tv = c.hostedTextView, let w = tv.window,
                  let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                           characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 0) else { return false }
            tv.keyDown(with: e)
            return true
        }
        func settle() async { await s.waitUntilSettled(); win.contentView?.layoutSubtreeIfNeeded(); c.settle(); await wait(0.2); win.contentView?.layoutSubtreeIfNeeded(); c.settle() }
        let textHeight0 = c.container.frame.height
        report("native reader search: the conversation is loaded for the search and nothing is open", s.loaded == 1 && !s.isOpen && s.hitKeys.isEmpty, "loaded=\(s.loaded) open=\(s.isOpen)")
        await shot(win, "native-reader-search-0-480-light.png")

        // 1. The bare key `/` (delivered to the text view) opens the search of this conversation; the box has the words typed in it; the header folds and the text gets less room.
        let sent = key("/")
        await settle()
        let textHeight1 = c.container.frame.height
        // At 480 pt the header is open (the tabs, the pills, the origin line): folding it gives back more than the panel takes, so the text has more room than before.
        report("native reader search: the key / opens the search of this conversation, and the header folds to make room for the panel", sent && s.isOpen && s.scope == .here && abs(textHeight1 - textHeight0) > 20,
               "sent=\(sent) open=\(s.isOpen) scope=\(s.scope) text height \(Int(textHeight0)) to \(Int(textHeight1))")

        // 2. Words that are in a message, a doorbell's instruction, a tool step, a reply that needs you and the agent's own messages. They are found in reading order; the one nearest
        // the place being read (the end) is current; the words are marked in the text that is drawn.
        s.type("zanzibar"); await settle()
        _ = await until(5) { s.marksDrawn >= 3 }
        let want = [ua(0) + ":in", ua(2) + ":steps", ua(3) + ":in", ua(4) + ":reply", ua(6) + ":notes"]
        report("native reader search: a word in a message, a step, a doorbell's instruction, a reply and the agent's messages is found in each, in reading order, with the last read first",
               s.hitKeys == want && s.currentKey == ua(6) + ":notes" && s.count == "5 of 5", "hits=\(s.hitKeys.count) current=\(s.currentKey ?? "nil") count=\(s.count)")
        report("native reader search: every occurrence in the text that is drawn is marked (the message, the reply and the agent's message; the instruction and the closed run are not drawn)",
               s.marksDrawn == 3 && s.marksOnRows == 0, "drawn=\(s.marksDrawn) rows=\(s.marksOnRows)")
        await shot(win, "native-reader-search-1-480-light.png")

        // 3. Enter and Shift+Enter go round the matches; the arrows are the same calls.
        s.submit(); await settle()
        let afterEnter = s.currentKey
        s.submit(backwards: true); await settle()
        let afterShiftEnter = s.currentKey
        s.step(-1); await settle()
        report("native reader search: Enter goes to the next match (past the last, to the first), Shift+Enter back, and the arrows do the same",
               afterEnter == ua(0) + ":in" && afterShiftEnter == ua(6) + ":notes" && s.currentKey == ua(4) + ":reply" && s.count == "4 of 5", "enter=\(afterEnter ?? "nil") shift=\(afterShiftEnter ?? "nil") arrow=\(s.currentKey ?? "nil")")

        // 4. The filters: each reads the parts it names.
        func filtered(_ who: String) async -> [String] { s.choose(who: who); await settle(); return s.hitKeys }
        let you = await filtered("you"), mate = await filtered("firstmate"), needs = await filtered("needs"), replies = await filtered("replies"), tools = await filtered("tools"), failed = await filtered("failed")
        let failedCount = s.count
        report("native reader search: the filters read what they name (You: your messages; Firstmate: the doorbell's words; Needs you: the open ask; Replies: replies and notes; Tools: steps; Failed: none here)",
               you == [ua(0) + ":in"] && mate == [ua(3) + ":in"] && needs == [ua(4) + ":reply"] && replies == [ua(4) + ":reply", ua(6) + ":notes"] && tools == [ua(2) + ":steps"] && failed.isEmpty && failedCount == "No matches",
               "you=\(you.count) firstmate=\(mate.count) needs=\(needs.count) replies=\(replies.count) tools=\(tools.count) failed=\(failed.count) \(failedCount)")
        s.type("quokka"); _ = await filtered("failed")
        report("native reader search: the Failed filter finds a word in a step that failed and not in one that worked", s.hitKeys == [ua(2) + ":steps"], "failed hits=\(s.hitKeys)")
        s.choose(who: "any")
        s.type("a"); await settle()
        report("native reader search: one letter is not a search, and the note says so", s.hitKeys.isEmpty && s.count == "" && s.note == "Type at least two characters.", "count=\(s.count) note=\(s.note)")

        // 5. A match in a tool step opens its run and tints the rows that hold the words.
        s.type("okapi"); await settle()
        report("native reader search: a word in a closed fold (the table cell and the paragraph past the fold of a long reply) and in a step's file are found", s.hitKeys == [ua(1) + ":reply", ua(2) + ":steps"], "hits=\(s.hitKeys)")
        if let at = s.hitKeys.firstIndex(of: ua(2) + ":steps") { s.chooseHit(at: at) }
        _ = await until(5) { m.openKeys(of: ua(2)).contains("run:0") && s.marksOnRows > 0 }
        c.settle(); await wait(0.2)
        report("native reader search: choosing a match in the steps opens the run and tints the step row that holds the words", m.openKeys(of: ua(2)).contains("run:0") && s.marksOnRows == 1,
               "open=\(m.openKeys(of: ua(2)).sorted()) rows=\(s.marksOnRows)")

        // 6. A match inside a closed fold: the fold opens in place, the table's cell is lit, and closing the search folds it back.
        if let at = s.hitKeys.firstIndex(of: ua(1) + ":reply") { s.chooseHit(at: at) }
        _ = await until(5) { m.openKeys(of: ua(1)).contains("reply") && s.marksInTables > 0 }
        c.settle(); await wait(0.2)
        report("native reader search: a word inside a closed fold, in a table's cell, opens the fold in place and lights the cell", m.openKeys(of: ua(1)).contains("reply") && s.marksInTables >= 1 && s.openedFoldKeys.contains(ua(1) + ":reply"),
               "open=\(m.openKeys(of: ua(1)).sorted()) tableMarks=\(s.marksInTables) opened=\(s.openedFoldKeys)")
        s.type("marmot"); await settle()
        if let at = s.hitKeys.firstIndex(of: ua(1) + ":reply") { s.chooseHit(at: at) }
        _ = await until(5) { s.marksDrawn >= 1 && s.currentKey == ua(1) + ":reply" }
        let top = c.turnTop(uid: ua(1)) ?? .nan
        report("native reader search: the word past the fold is marked, and the window is put where the first mark is in view", s.marksDrawn >= 1 && top < 8, "drawn=\(s.marksDrawn) turn top \(Int(top)) pt")
        await shot(win, "native-reader-search-2-480-light.png")
        s.close()
        c.settle(); await wait(0.2)
        report("native reader search: closing the search folds back what it opened, takes the marks off and gives the text its room", !s.isOpen && !m.openKeys(of: ua(1)).contains("reply") && !m.openKeys(of: ua(2)).contains("run:0")
                 && s.marksDrawn == 0 && abs(c.container.frame.height - textHeight0) < 2, "open=\(s.isOpen) reply=\(m.openKeys(of: ua(1)).contains("reply")) run=\(m.openKeys(of: ua(2)).contains("run:0")) drawn=\(s.marksDrawn) height \(Int(c.container.frame.height)) of \(Int(textHeight0))")

        // 7. All conversations: Shift+Cmd+F, with only this conversation loaded: the note says so; the list is on.
        let allOpened = m.searchKey("f", shift: true)
        s.type("zanzibar"); await settle()
        report("native reader search: Shift+Cmd+F opens the search of all conversations with the list, and the note says what it looks in (this app has loaded 1 of the 2)",
               allOpened && s.scope == .all && s.rowsListed == 5 && s.note == "Looks in the conversations this app has loaded (1 of 2). Open a conversation to load it.", "opened=\(allOpened) scope=\(s.scope) rows=\(s.rowsListed) note=\(s.note)")
        // The other conversation is shown: it is loaded now, the search stays on, and the list has two groups, the newest first.
        m.show(session: B)
        _ = await until(15) { m.phase == .ready && m.whole && m.session == B && s.loaded == 2 }
        await settle()
        report("native reader search: a search of all conversations stays on across conversations, and a conversation shown joins it: two groups, the newest conversation first",
               s.isOpen && s.scope == .all && s.groupsListed == ["Search B 1", "Search A 5"] && s.note == "Looks in 2 conversations on the reader.", "groups=\(s.groupsListed) note=\(s.note) loaded=\(s.loaded)")
        // A row of the other conversation: it is shown at the turn.
        let aRow = s.hitConversations.firstIndex(of: A) ?? 0
        s.chooseHit(at: aRow)
        _ = await until(15) { m.entry?.id == A && m.phase == .ready && m.whole && s.marksDrawn >= 1 }
        report("native reader search: a row of another conversation shows that conversation and the match, and the search stays on", m.entry?.id == A && s.isOpen && s.scope == .all && s.marksDrawn >= 1,
               "entry=\(m.entry?.id.prefix(8) ?? "nil") open=\(s.isOpen) drawn=\(s.marksDrawn)")
        await shot(win, "native-reader-search-3-480-light.png")
        s.close()

        // 8. Each conversation keeps its own search, and the search comes back with its conversation.
        s.open(.here)
        s.type("okapi"); await settle()
        s.choose(who: "tools"); await settle()
        m.show(session: B)
        _ = await until(15) { m.phase == .ready && m.whole && m.session == B }
        await settle()
        let waiting = s.parkedConversations
        let offB = !s.isOpen
        m.show(session: A)
        _ = await until(15) { m.phase == .ready && m.whole && m.session == A }
        await settle()
        report("native reader search: a search of this conversation waits for its conversation and comes back with its words and its filter",
               offB && waiting == [A] && s.isOpen && s.scope == .here && s.currentWho == "tools" && s.hitKeys == [ua(2) + ":steps"] && s.parkedConversations.isEmpty, "waited=\(waiting.map { String($0.prefix(8)) }) open=\(s.isOpen) who=\(s.currentWho) hits=\(s.hitKeys)")
        s.close()

        // 9. The keys: Cmd+F opens this conversation's search; pressed again it takes the box (or falls through to the Mac's find from the box); Cmd+G steps.
        let f1 = m.searchKey("f")
        s.choose(who: "any")   // the filter stays as it was left, as the page keeps it
        s.type("zanzibar"); await settle()
        let g1 = m.searchKey("g"), g2 = m.searchKey("g", shift: true)
        report("native reader search: Cmd+F opens the search, Cmd+G and Shift+Cmd+G step through the matches while it is open", f1 && s.isOpen && g1 && g2 && s.hitKeys.count == 5,
               "f=\(f1) g=\(g1) shiftG=\(g2) open=\(s.isOpen)")
        s.close()
        report("native reader search: Cmd+G is the system's while the search is closed", !m.searchKey("g"), "taken=\(m.searchKey("g"))")

        // 10. Narrow and dark: the panel at 300 pt (the scope chips shorten), and both appearances, as pictures.
        s.open(.here)
        s.type("zanzibar"); await settle()
        _ = await until(5) { s.marksDrawn >= 1 }
        await shot(win, "native-reader-search-4-480-light-here.png")
        func variant(width: CGFloat, dark: Bool, all: Bool) async {
            guard let (v, w) = await open(live, session: A, width: width, height: 760, dark: dark, turns: 8, wait: wait) else { report("native reader search: a reader of \(Int(width)) pt opens", false, "it did not open"); return }
            defer { v.release() }
            if all {
                // The other conversation is loaded too, so the list has two groups.
                v.show(session: B)
                _ = await NativeReaderCheck.until(wait, 15) { v.phase == .ready && v.whole && v.session == B && v.search.loaded == 2 }
                v.show(session: A)
                _ = await NativeReaderCheck.until(wait, 15) { v.phase == .ready && v.whole && v.session == A }
            }
            // The page opens a conversation at its first turn when it is linked to: the window is at the top, so the match nearest the place being read is the first one.
            v.controller.scrollToTurn(uid: ua(0)); v.controller.settle(); await wait(0.3)
            v.search.open(all ? .all : .here)
            v.search.type("zanzibar")
            await v.search.waitUntilSettled(); v.controller.settle(); await wait(0.5); w.contentView?.layoutSubtreeIfNeeded(); v.controller.settle(); await wait(0.2)
            await shot(w, "native-reader-search-\(Int(width))-\(dark ? "dark" : "light")-\(all ? "all" : "here").png")
            if !all { v.search.type("nonesuch"); await v.search.waitUntilSettled(); w.contentView?.layoutSubtreeIfNeeded(); await wait(0.3); await shot(w, "native-reader-search-\(Int(width))-\(dark ? "dark" : "light")-none.png") }
            v.search.close()
        }
        for (w, d) in [(480.0, false), (480.0, true), (300.0, false), (300.0, true)] { await variant(width: w, dark: d, all: false); await variant(width: w, dark: d, all: true) }
        s.close()

        // 11. A match inside a closed run of wake-ups (slice Q6): the run, the turn's folded row and its long reply open and the word is marked, and closing the search folds all
        // of it back. The same from a search of all conversations held while another conversation is on screen.
        var exchanges = FX.wakesExchanges(id: FX.wakesSession)
        exchanges[5]["reply"] = "A pangolin sleeps here."
        exchanges[6]["reply"] = (0..<120).map { "rep\($0)" }.joined(separator: " ") + "\n\nThe hidden pangolin sits at the end of a long reply."
        for n in [5, 6] { exchanges[n]["reply_words"] = nil }
        let leader = FX.wakesConversation()
        let wakes = dir.appendingPathComponent("wakes")
        try? FX.write([FX.Conversation(id: leader.id, pane: leader.pane, exchanges: exchanges, objectFields: leader.objectFields), FX.searchConversations()[1]], to: wakes)
        guard let (l, lwin) = await open(wakes, session: FX.wakesSession, width: 480, height: 760, dark: false, turns: FX.wakesTurns, wait: wait) else {
            report("native reader search: the leader conversation with its closed runs opens", false, "it did not open in 20 s"); return
        }
        defer { l.release() }
        func lu(_ n: Int) -> String { FX.uid(FX.wakesSession, n) }
        let runRow = "\(FX.wakesRuns[0].count) wake-ups, nothing new"
        func calm() async { await l.search.waitUntilSettled(); lwin.contentView?.layoutSubtreeIfNeeded(); l.controller.settle(); await wait(0.2); lwin.contentView?.layoutSubtreeIfNeeded(); l.controller.settle() }
        func opened() -> Bool { l.openKeys(of: lu(2)).contains("wakerun") && l.openKeys(of: lu(6)).isSuperset(of: ["fold", "reply"]) && l.controller.turnText(lu(6)).contains("hidden pangolin") && l.search.marksDrawn >= 1 }
        func foldedBack() -> Bool { [2, 5, 6].allSatisfy { l.openKeys(of: lu($0)).isEmpty } && l.controller.storage.string.contains(runRow) && !l.controller.storage.string.contains("pangolin") }
        func inWindow(_ y: CGFloat?) -> Bool { y.map { $0 > -1 && $0 < l.controller.viewportHeight } ?? false }
        func state() -> String { "open=\([2, 5, 6].map { l.openKeys(of: lu($0)).sorted() }) drawn=\(l.search.marksDrawn) row=\(l.controller.storage.string.contains(runRow)) row top=\(Int(l.controller.turnTop(uid: lu(2)) ?? -9999)) mark top=\(Int(l.searchMarkTop ?? -9999))" }
        report("native reader search: the leader conversation's first run of wake-ups is closed before the search", foldedBack(), state())
        l.search.open(.here); l.search.type("pangolin"); await calm()
        _ = await until(5) { opened() }
        await calm()
        report("native reader search: a match in a closed run of wake-ups opens the run, the turn's row and its long reply, marks the word and brings it into view",
               opened() && !l.controller.storage.string.contains(runRow) && inWindow(l.searchMarkTop), state())
        await shot(lwin, "native-reader-search-5-480-light-run.png")
        l.search.close(); await calm()
        report("native reader search: closing the search puts the run's row back and in the window, with the turns' rows closed", foldedBack() && inWindow(l.controller.turnTop(uid: lu(2))), state())
        l.show(session: B)
        _ = await until(15) { l.phase == .ready && l.whole && l.session == B && l.search.loaded == 2 }
        await calm()
        l.search.open(.all); l.search.type("pangolin"); await calm()
        let there = l.search.hitKeys.firstIndex(of: lu(6) + ":reply")
        if let there { l.search.chooseHit(at: there) }
        _ = await until(15) { l.entry?.id == FX.wakesSession && l.phase == .ready && l.whole && opened() }
        await calm()
        report("native reader search: a match in another conversation's closed run, from a search of all conversations, opens it there", there != nil && opened(), state())
        await shot(lwin, "native-reader-search-6-480-light-run-all.png")
        l.search.close(); await calm()
        report("native reader search: closing that search folds the other conversation's run back too, its row in the window", foldedBack() && inWindow(l.controller.turnTop(uid: lu(2))), state())
    }

}
