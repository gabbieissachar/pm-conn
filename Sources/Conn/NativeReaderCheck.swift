// `--ui-check` steps for the native reader (README "The native reader"). Everything runs in this process on made-up conversations in a
// temporary folder (`FakeReaderData`): the fixture's five markdown shapes, and a 3,009-turn conversation with about 1,200 tables written
// for the run. Nothing is read from the reader's server, copy writes to a private pasteboard, and the build cache is a temporary folder.
//   CONN_UI_CHECK_ONLY=native-reader ./run.sh --fixture --ui-check     these steps alone (the setting is turned on in this process)
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                       pictures of the column, light and dark
//   CONN_NATIVE_READER_CHECK_TURNS=<n>                                    a smaller long conversation (default 3009)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    static func ms(_ s: Double?) -> String { s.map { String(format: "%.0f ms", $0 * 1000) } ?? "none" }
    static func footprintMB() -> Double { Double(ProcessUsage.read(getpid())?.footprint ?? 0) / ProcessUsage.mebibyte }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    static func until(_ wait: Wait, _ timeout: Double, _ done: () -> Bool) async -> Double {
        let start = Date()
        while !done() && Date().timeIntervalSince(start) < timeout { await wait(0.05) }
        return Date().timeIntervalSince(start)
    }

    /// Chooses an agent and waits until the Reader column is on its conversation, with nothing of the choice left to happen. Choosing an agent pins the column
    /// to its conversation 0.35 s later (`AppModel.pinReader`, debounced), and the column coming back on screen pins it the same way. A check that begins with
    /// the column already on that conversation (the Watch check leaves it so: ending Watch for a moment brings the column back, and its pin loads the selected
    /// agent's conversation) would find the wait for the conversation true at once, go on to show a conversation of its own, and have the pin take the column
    /// away from it a moment later (ROADMAP N171). So the debounce is waited out first, and the wait for the conversation comes after it. False when the column
    /// is not on the conversation after 15 s: a caller stops with one failing step that says so, and does not go on to fail many steps on the wrong text.
    static func follow(_ agent: AgentRef, session: String, model: AppModel, wait: Wait) async -> Bool {
        model.select(agent)
        await wait(pinDelay)
        _ = await until(wait, 15) { model.nativeReader.phase == .ready && model.nativeReader.whole && model.nativeReader.session == session }
        return model.nativeReader.phase == .ready && model.nativeReader.whole && model.nativeReader.session == session
    }

    /// The pin's debounce (0.35 s in `AppModel.pinReader`) and a margin for the main queue to deliver it.
    static let pinDelay = 0.9

    static func run(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader
        let c = reader.controller
        let webBoxBefore = model.web.readerBox != nil
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance)

        // 1. The setting on: the Reader tab shows the native reader for the selected agent, and the column makes no web page.
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        guard let shapesAgent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) else {
            report("native reader: the fixture has the agent of the shapes conversation", false, "no agent with session \(FakeReaderData.fixtureSessions[0])"); return
        }
        model.select(shapesAgent.id)
        let t1 = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FakeReaderData.fixtureSessions[0] }
        report("native reader: choosing an agent shows its conversation in the Reader column", reader.phase == .ready && reader.turnCount == 5,
               "phase=\(reader.phase) turns=\(reader.turnCount) title=\(reader.title) after=\(String(format: "%.1f", t1)) s")
        // The column shows no web page: none was made, or one made earlier in this run (another check, the asks) is in no window.
        let pageShown = model.web.readerBox?.webView.window != nil
        report("native reader: the column shows no reader web page", !pageShown, "readerBoxMade=\(model.web.readerBox != nil) madeBefore=\(webBoxBefore) inAWindow=\(pageShown)")
        report("native reader: the text view is TextKit 2", c.isTextKit2, "textKit2=\(c.isTextKit2)")
        await wait(0.5)
        await shot(model, "native-reader-shapes-light.png")

        // 1b. The wide table's reply is longer than 90 words, so it is clipped by height, inside its table, until a click on "Show full reply" opens it.
        let shapesFirst = FakeReaderData.uid(FakeReaderData.fixtureSessions[0], 0)
        let clipped = !c.turnText(shapesFirst).contains("After the table.") && c.turnText(shapesFirst).contains("Show full reply (")
        reader.toggle("reply", atTurn: 0)
        c.settle(); await wait(0.3)
        report("native reader: a long reply with a table is clipped by height and whole once it opens", clipped && c.turnText(shapesFirst).contains("After the table.") && c.tableCount == 1, "clipped=\(clipped) openTables=\(c.tableCount)")

        // 2. The table: one attachment, drawn by a host from the pool.
        c.scrollToTable(0); await wait(0.3); c.settle(); await wait(0.3)
        report("native reader: the wide table is one attachment drawn by a pooled host", c.tableCount == 1 && TablePool.lent >= 1 && TablePool.made >= 1,
               "tables=\(c.tableCount) lent=\(TablePool.lent) made=\(TablePool.made) style=\(TablePool.style.rawValue)")
        await shot(model, "native-reader-table-light.png")

        // 3. Find sees words inside the table, lights the cell and scrolls the table to it.
        let hits = c.search(FakeReaderData.tableWord)
        if let h = hits.first { c.show(h) }
        await wait(0.4)
        let cur = c.tableFindCurrent()
        report("native reader: find reaches a word inside a table and lights its cell", hits.count == 1 && cur?.table == 0 && cur?.row == 6 && cur?.col == 13,
               "hits=\(hits.count) current=\(cur.map { "table \($0.table) row \($0.row) col \($0.col)" } ?? "none")")
        await shot(model, "native-reader-find-in-table-light.png")
        c.clearHighlights()

        // 4. A selection across the table copies it whole, as tab-separated rows (decision NR10), to a private pasteboard.
        let pb = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.native-reader-check.\(UUID().uuidString)"))
        let r = c.range(ofTurns: 0, through: 1)
        c.selectedRange = r
        _ = c.write(r, to: pb)
        let copied = pb.string(forType: .string) ?? ""
        let lines = copied.components(separatedBy: "\n")
        let headerRow = lines.first { $0.hasPrefix("Col 1 ") } ?? ""
        let markRow = lines.first { $0.hasSuffix("\(FakeReaderData.tableWord) 6") } ?? ""
        report("native reader: copy across a table gives its rows as tab-separated lines",
               headerRow.components(separatedBy: "\t").count == 14 && markRow.components(separatedBy: "\t").count == 14 && copied.contains("After the table.") && !copied.contains("\u{FFFC}"),
               "chars=\(copied.count) headerCells=\(headerRow.components(separatedBy: "\t").count) markCells=\(markRow.components(separatedBy: "\t").count)")
        pb.releaseGlobally()
        c.selectedRange = NSRange(location: 0, length: 0)

        model.appearance = .dark; await wait(0.6)
        c.scrollToTable(0); await wait(0.4)
        await shot(model, "native-reader-table-dark.png")
        model.appearance = saved.appearance; await wait(0.3)

        // 4b. Slice B's chrome, on the "Turn chrome" conversation: a fold opens in place, the header's tags, code boxes with Copy, tool steps and messages,
        // file and web links, pictures. Clicks go through `activate(link:atOffset:)`, the function a click on the text ends in.
        let chrome = FakeReaderData.chromeSession
        func cu(_ n: Int) -> String { FakeReaderData.uid(chrome, n) }
        func toggle(_ key: String) -> String { "conn-reader:toggle?k=\(key)" }
        let copyLink = "conn-reader:copy"
        let fileLinkPrefix = "conn-reader:file"
        func click(_ link: String, turn n: Int, index: Int = 0) -> Bool {
            guard let at = c.offset(ofLink: link, inTurn: cu(n), index: index) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        /// The head of a turn's text: its message line, its message and the reply card's header line, where the tags sit (slice Q3 moved them off the message line).
        func firstLine(_ n: Int) -> String { String(c.turnText(cu(n)).prefix(400)) }
        /// Whether the label sits in the turn's head with a tinted background.
        func tagged(_ n: Int, _ label: String) -> Bool {
            guard let start = c.turnStart(cu(n)), let r = firstLine(n).range(of: label) else { return false }
            let at = start + (firstLine(n) as NSString).range(of: label).location + 2
            _ = r
            return c.storage.attribute(.backgroundColor, at: at, effectiveRange: nil) != nil
        }
        let openedBefore = reader.session
        // The conversation is written into a folder of this run, with a markdown path inside that folder: the file the path names is the check's own.
        let chromeDir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-chrome-\(UUID().uuidString)")
        let notesFile = chromeDir.appendingPathComponent("notes/plan.md")
        try? FileManager.default.createDirectory(at: notesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "# Plan\n\nOpened from a path in the native reader.\n".write(to: notesFile, atomically: true, encoding: .utf8)
        let dataFile = notesFile.deletingLastPathComponent().appendingPathComponent("data.tsv")
        try? "Item\tCount\napples\t3\n".write(to: dataFile, atomically: true, encoding: .utf8)
        try? FakeReaderData.write([.init(id: chrome, pane: "Turn chrome", exchanges: FakeReaderData.chromeExchanges(id: chrome, path: notesFile.path), outputs: FakeReaderData.chromeOutputs(id: chrome))], to: chromeDir.appendingPathComponent("live"))
        let sourceBeforeChrome = reader.source
        reader.source = FolderReaderSource(folder: chromeDir.appendingPathComponent("live"))
        reader.show(session: chrome)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == chrome && reader.turnCount == 13 }
        c.settle(); await wait(0.4)
        let shown0 = c.turnText(cu(0))
        let words0 = shown0.range(of: #"Show full reply \((\d+) words\)"#, options: .regularExpression).map { String(shown0[$0]) } ?? "none"
        report("native reader chrome: a long reply is clipped by height, with its word count", reader.turnCount == 13 && shown0.contains("alpha1 ") && !shown0.contains("The end of the long reply.") && words0 != "none",
               "turns=\(reader.turnCount) label=\(words0) turn0 chars=\(shown0.count) (was on \(openedBefore.map { String($0.prefix(8)) } ?? "nothing"))")
        await shot(model, "native-reader-chrome-top-light.png")

        // The fold opens in place: a fold is clicked in the window, so the turn is on screen; its top line stays where it was and what is below it moves down.
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.3)
        let top0 = c.turnTop(uid: cu(0)) ?? .nan, top1 = c.turnTop(uid: cu(1)) ?? .nan
        let lengthFolded = c.length
        let openStart = Date()
        let opened0 = click(toggle("reply"), turn: 0)
        let openMs = Date().timeIntervalSince(openStart)
        c.settle(); await wait(0.3)
        let top0After = c.turnTop(uid: cu(0)) ?? .nan, top1After = c.turnTop(uid: cu(1)) ?? .nan
        report("native reader chrome: opening a fold in the window shows the whole reply, keeps its top line still and moves what is below it down",
               opened0 && c.turnText(cu(0)).contains("The end of the long reply.") && c.turnText(cu(0)).contains("Show less") && c.length > lengthFolded && abs(top0After - top0) < 1 && top1After > top1 + 20 && reader.openKeys(of: cu(0)) == ["reply"],
               "grew \(c.length - lengthFolded) chars in \(ms(openMs)); turn 0's top \(Int(top0)) to \(Int(top0After)) pt; turn 1's top \(Int(top1)) to \(Int(top1After)) pt")
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-chrome-open-light.png")
        // The code box of that reply is a box fragment, and its Copy puts exactly the code on a private pasteboard.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.native-reader-chrome.\(UUID().uuidString)"))
        c.codePasteboard = pasteboard
        let copiedCode = click(copyLink, turn: 0) ? (pasteboard.string(forType: .string) ?? "") : "no link"
        let boxesOpen = c.boxFragmentCount()
        report("native reader chrome: a code block is one box with Copy, which puts exactly its code on the pasteboard",
               copiedCode == FakeReaderData.chromeCode && boxesOpen >= 3 && !copiedCode.contains("\u{2028}"),
               "boxFragments=\(boxesOpen) copiedLines=\(copiedCode.components(separatedBy: "\n").count) copied=\(copiedCode == FakeReaderData.chromeCode ? "exact" : "different")")
        let shellCode = click(copyLink, turn: 8, index: 0) ? (pasteboard.string(forType: .string) ?? "") : "no link"
        let plainCode = click(copyLink, turn: 8, index: 1) ? (pasteboard.string(forType: .string) ?? "") : "no link"
        report("native reader chrome: each box of a reply copies its own code, with or without a language", shellCode == "grep -rn \"needle\" Sources/ | head\nls -la" && plainCode == "plain text\nsecond line", "shell=\(shellCode.count) chars plain=\(plainCode.count) chars")
        pasteboard.releaseGlobally()
        c.codePasteboard = .general
        // The button says how it went for a moment (slice Q8), then is Copy again.
        let saidCopied = c.turnText(cu(8)).contains("Copied")
        await wait(c.copyNoteSeconds + 0.5); c.settle()
        report("native reader chrome: Copy says Copied for a moment and then Copy again", saidCopied && !c.turnText(cu(8)).contains("Copied"), "said=\(saidCopied)")
        // Folding it again gives the folded text back, character for character.
        _ = click(toggle("reply"), turn: 0)
        c.settle()
        report("native reader chrome: folding again gives the folded text back", c.length == lengthFolded && reader.openKeys(of: cu(0)).isEmpty, "length \(lengthFolded) to \(c.length)")

        // A reply that asks you something still open folds like any other (slice C4); this one has no asking line past the first two and no sheet, so no
        // box is drawn over it (`native-reader-c4` checks the box).
        let ask = c.turnText(cu(1))
        report("native reader chrome: a long reply with an open ask folds like any other, and with nothing to list has no box", ask.contains("Show full reply (") && !ask.contains("gamma300") && ask.contains("gamma1 ") && c.askBoxFragmentCount() == 0, "asks chars=\(ask.count)")

        // The header's tags.
        let wanted: [(Int, [String])] = [(1, ["Needs you"]), (2, ["Answered"]), (3, ["Asked"]), (4, ["Answered in chat", "Typed ask"]), (5, ["No reply"]), (6, ["Answered below"]), (7, ["No reply", "Reminds you of open items"])]
        var missing: [String] = []
        for (n, labels) in wanted { for l in labels where !firstLine(n).contains(l) || !tagged(n, l) { missing.append("turn \(n) \(l)") } }
        report("native reader chrome: each turn's header carries its tags on a tinted label", missing.isEmpty && !firstLine(0).contains("No reply") && !firstLine(0).contains("Needs you"), "missing=\(missing.isEmpty ? "none" : missing.joined(separator: ", "))")
        c.scrollToTurn(uid: cu(1)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-chrome-tags-light.png")

        // Tool steps and messages.
        let t9 = c.turnText(cu(9))
        report("native reader chrome: a run of steps is one folded row and a long message folds",
               t9.contains("\u{25B6}\u{FE0E} 7 steps · 1 failed") && t9.contains("\u{25B6}\u{FE0E} 5 steps · edited 1 file") && !t9.contains("grep -rn") && t9.contains("First I looked around.") && t9.contains("Show full message ("),
               "turn 9 chars=\(t9.count)")
        // A real click, a down and an up, on a line that is a button across the column (parity slice Q8): on its words first, the control that says a click
        // reaches the text at all, then on its empty far end. The down goes to the text view itself: the window keeps the first click of a window that is not
        // the key one (`CheckClick.press`), and a test window never is. `did` says whether the line's button acted.
        func realClick(_ link: String, farEnd: Bool) async -> (how: String, reached: Bool) {
            guard let at = c.offset(ofLink: link, inTurn: cu(9)) else { return ("no such link", false) }
            c.bringLineOnScreen(atOffset: at); await wait(0.4)
            guard let spot = c.clickPoints(ofButtonLineAt: at), let win = spot.view.window else { return ("the line is not on screen as a button", false) }
            let point = spot.view.convert(farEnd ? spot.farEnd : spot.words, to: nil)
            let hit = WatchResizeCheck.hit(point, in: win)
            CheckClick.press(at: point, in: win, on: spot.view); await wait(0.5)
            // The point is the text view's own, or a view of it: a view in front of the row would take a person's click, and this step would not say so.
            let reached = hit.map { $0 === spot.view || $0.isDescendant(of: spot.view) } ?? false
            return ("clicked at x=\(Int(point.x)) y=\(Int(point.y)), hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing")\(CheckClick.skew(of: win).map { ", " + $0 } ?? "")", reached)
        }
        let turn9 = c.uids.firstIndex(of: cu(9)) ?? 0
        func runOpen() -> Bool { reader.openKeys(of: cu(9)).contains("run:0") }
        for farEnd in [false, true] {
            let (how, reached) = await realClick(toggle("run:0"), farEnd: farEnd)
            let opened = runOpen()
            report("native reader chrome: a real click on \(farEnd ? "the empty far end" : "the words") of a closed run's row opens it", opened && reached, how)
            if opened { reader.toggle("run:0", atTurn: turn9); c.settle(); await wait(0.3) }
        }
        _ = click(toggle("run:0"), turn: 9); _ = click(toggle("run:7"), turn: 9)
        let t9open = c.turnText(cu(9))
        report("native reader chrome: a run opens to its steps, each with its kind, summary, lines and failure",
               t9open.components(separatedBy: "Ran\tgrep -rn").count - 1 == 7 && t9open.contains("Edited\tSources/Area/") && t9open.contains("+10 \u{2212}7") && t9open.contains("failed") && t9open.components(separatedBy: "Read\tSources/Area/").count - 1 == 4,
               "ranRows=\(t9open.components(separatedBy: "Ran\tgrep -rn").count - 1) readRows=\(t9open.components(separatedBy: "Read\tSources/Area/").count - 1)")
        c.scrollToTurn(uid: cu(9)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-chrome-steps-light.png")
        // The step sheet (the owner's answer Q3, as on the web page): a click on a step row opens it, its output is fetched from the reader's steps route
        // (the made-up folder here, with the same layout) and shown as its last lines, with Format, Copy, Prev and Next and the two "show all" buttons.
        func outputsReady() -> Bool { if case .ready = reader.stepOutputs { return true }; return false }
        let cmd0 = "cd /r && grep -rn column Sources/ | head -20; echo done"
        let stepClick = click("conn-reader:step?i=0", turn: 9)
        _ = await until(wait, 10) { outputsReady() }
        c.settle(); await wait(0.5)
        var sc = reader.sheetContent
        var out0 = ""
        if case .code(let text, _)? = sc?.output.first { out0 = text }
        report("native reader step sheet: a click on a step row opens its sheet, and the output is fetched once and shown as its last 12 lines with Show all",
               stepClick && reader.sheet?.index == 0 && sc?.kind == "Ran" && sc?.command?.original == cmd0 && out0.hasPrefix("match 29") && out0.hasSuffix("match 40") && sc?.output.contains(.showAll(total: 40)) == true && sc?.position == "Step 1 of 12",
               "clicked=\(stepClick) position=\(sc?.position ?? "-") outputLines=\(out0.components(separatedBy: "\n").count)")
        await shot(model, "native-reader-step-sheet-light.png")
        // Format lays the command out; Copy still copies it as it was (a private pasteboard).
        let stepBoard = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.native-reader-sheet.\(UUID().uuidString)"))
        c.codePasteboard = stepBoard
        reader.toggleFormat()
        let laid = reader.sheetContent?.command?.shown ?? ""
        reader.copyStepCommand()
        let copiedStep = stepBoard.string(forType: .string) ?? ""
        report("native reader step sheet: Format lays the command out one statement per line and Copy copies it as it was", laid == "cd /r &&\n  grep -rn column Sources/ |\n  head -20\necho done" && copiedStep == cmd0 && reader.stepFormat,
               "laidOutLines=\(laid.components(separatedBy: "\n").count) copiedOriginal=\(copiedStep == cmd0)")
        await shot(model, "native-reader-step-sheet-format-light.png")
        reader.toggleFormat()
        stepBoard.releaseGlobally(); c.codePasteboard = .general
        // Show all lines, then Next and Prev: a new step starts with its own buttons.
        reader.showAllOutput()
        var allText = ""
        if case .code(let text, _)? = reader.sheetContent?.output.first { allText = text }
        reader.moveStep(by: 1)
        var jsonText = ""
        if case .code(let text, _)? = reader.sheetContent?.output.first { jsonText = text }
        let askedOnce = reader.sheet?.allOutput == false && jsonText.hasPrefix("{\n  \"field1\"")
        reader.moveStep(by: -1)
        report("native reader step sheet: Show all lines, then Next and Prev (a JSON result reads from its start)", allText.hasPrefix("match 1\n") && allText.hasSuffix("match 40") && askedOnce && reader.sheet?.index == 0, "allLines=\(allText.components(separatedBy: "\n").count) jsonFirstLine=\(jsonText.components(separatedBy: "\n").first ?? "-")")
        // A failed step shows the tail it kept, then the whole output with the size note.
        reader.openStep(3, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        sc = reader.sheetContent
        var failedText = ""
        if case .code(let text, let bad)? = sc?.output.first, bad { failedText = text }
        let sizeNote = sc?.output.contains { if case .note(let n) = $0 { return n.hasPrefix("The copy keeps the last") && n.hasSuffix("of 9,000 characters.") } else { return false } } ?? false
        report("native reader step sheet: a failed step shows its output in red with the size the copy keeps", sc?.failed == true && failedText.hasSuffix("got 2") && failedText.contains("test output line 80") && sizeNote, "failedLines=\(failedText.components(separatedBy: "\n").count) sizeNote=\(sizeNote)")
        // A change shows 12 rows and then all of them; a kept step and a step with no output say what they are.
        reader.openStep(7, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        let rows12 = reader.sheetContent?.diff?.rows.count ?? 0, hiddenRows = reader.sheetContent?.diff?.hidden ?? 0
        await wait(0.3); await shot(model, "native-reader-step-sheet-diff-light.png")
        reader.showAllDiff()
        let rowsAll = reader.sheetContent?.diff?.rows.count ?? 0
        reader.openStep(2, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        let keptNote = reader.sheetContent?.output
        reader.openStep(8, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        let readNote = reader.sheetContent?.output
        report("native reader step sheet: a change shows 12 rows then all, and a dotfile step and a file read say their text is never kept",
               rows12 == 12 && hiddenRows == 8 && rowsAll == 20 && keptNote == [.note("Not kept: this touched a dotfile or a credential path.")] && readNote == [.note("120 lines read. The text of a file the agent read is never kept.")],
               "rows \(rows12) then \(rowsAll) (hidden \(hiddenRows))")
        model.appearance = .dark; await wait(0.6)
        reader.openStep(3, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        await wait(0.4); await shot(model, "native-reader-step-sheet-failed-dark.png")
        model.appearance = saved.appearance; await wait(0.3)
        reader.closeStep()
        report("native reader step sheet: Close takes the sheet away", reader.sheet == nil && reader.sheetContent == nil, "sheet=\(reader.sheet == nil ? "closed" : "open")")
        await wait(0.6)
        // The same on a step's own row, one with no counts at its right and one with them: the row's button opens that step's sheet.
        for (i, farEnd, row) in [(0, false, "a row with no counts"), (0, true, "a row with no counts"), (7, true, "a row with counts")] {
            let (how, reached) = await realClick("conn-reader:step?i=\(i)", farEnd: farEnd)
            report("native reader chrome: a real click on \(farEnd ? "the empty far end" : "the words") of \(row) opens its step", reader.sheet?.index == i && reached, "\(how), step=\(reader.sheet.map { String($0.index) } ?? "none")")
            reader.closeStep(); c.settle(); await wait(0.6)
        }
        let t10 = c.turnText(cu(10))
        let earlierShut = t10.contains("2 earlier messages") && !t10.contains("Message 1 on the way.") && t10.contains("Message 10 on the way.")
        _ = click(toggle("earlier"), turn: 10)
        let t10open = c.turnText(cu(10))
        report("native reader chrome: only the newest 8 messages show, the earlier ones open from a count", earlierShut && t10open.contains("Message 1 on the way.") && t10open.contains("Hide earlier messages"), "closed=\(earlierShut) open chars=\(t10open.count)")

        // Links: a markdown path opens in the Editor (through the app's own check of the path), a web link is left to the system, a picture is a placeholder.
        let savedMode = model.mode
        defer { for d in model.editor.docs { _ = model.editor.close(d) }; model.mode = savedMode }
        let fileLinks = c.linkCount(prefix: fileLinkPrefix, inTurn: cu(8))
        model.toastText = nil
        let clickedFile = click(ReaderController.fileLink(forPath: notesFile.path), turn: 8)
        await wait(0.6)
        let sameFile = model.editor.current?.url?.resolvingSymlinksInPath().path == notesFile.resolvingSymlinksInPath().path
        report("native reader chrome: a file path in a reply opens in the Editor, and only a path or a code span that is only a path is a link (a command, a slash command and a relative path are not)",
               fileLinks == 3 && clickedFile && model.mode == .editor && sameFile, "fileLinksInTurn=\(fileLinks) clicked=\(clickedFile) mode=\(model.mode.rawValue) open=\(model.editor.current?.url?.lastPathComponent ?? "-")")
        for d in model.editor.docs { _ = model.editor.close(d) }
        model.mode = savedMode
        // Any file the Editor opens, not only markdown: the table file in the same reply opens as a table.
        let clickedData = click(ReaderController.fileLink(forPath: dataFile.path), turn: 8)
        await wait(0.6)
        let sameData = model.editor.current?.url?.resolvingSymlinksInPath().path == dataFile.resolvingSymlinksInPath().path
        report("native reader chrome: a tab-separated file named in a reply opens in the Editor too (any file the Editor can open)", clickedData && model.mode == .editor && sameData, "clicked=\(clickedData) mode=\(model.mode.rawValue) open=\(model.editor.current?.url?.lastPathComponent ?? "-")")
        for d in model.editor.docs { _ = model.editor.close(d) }
        model.mode = savedMode; model.toastText = nil; model.toastDetail = nil
        let goneClick = c.activate(link: ReaderController.fileLink(forPath: chromeDir.appendingPathComponent("notes/gone.md").path), atOffset: c.turnStart(cu(8)) ?? 0)
        await wait(0.3)
        report("native reader chrome: a path that is not there opens nothing and says so", goneClick && model.mode == savedMode && model.editor.docs.isEmpty && model.toastText?.hasPrefix("Conn did not open") == true && model.toastDetail == "It does not exist",
               "mode=\(model.mode.rawValue) toast=\(model.toastText ?? "nil") / \(model.toastDetail ?? "nil")")
        model.toastText = nil; model.toastDetail = nil
        let t11 = c.turnText(cu(11))
        let webLinked = c.offset(ofLink: "https://example.com/notes", inTurn: cu(11)) != nil
        report("native reader chrome: a web link is left to the browser and a picture is its description, a link to its web address, and is never fetched",
               webLinked && !c.activate(link: "https://example.com/notes", atOffset: 0) && !t11.contains("Picture") && !t11.contains("[image:") && t11.contains("A diagram of the cache") && c.offset(ofLink: "https://example.com/cache.png", inTurn: cu(11)) != nil,
               "webLink=\(webLinked)")
        c.scrollToTurn(uid: cu(11)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-chrome-links-light.png")

        model.appearance = .dark; await wait(0.6)
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-chrome-open-dark.png")
        c.scrollToTurn(uid: cu(8)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-chrome-code-dark.png")
        c.scrollToTurn(uid: cu(1)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-chrome-tags-dark.png")
        model.appearance = saved.appearance; await wait(0.3)
        reader.source = sourceBeforeChrome
        try? FileManager.default.removeItem(at: chromeDir)
        reader.show(session: FakeReaderData.fixtureSessions[0])
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FakeReaderData.fixtureSessions[0] }

        // 4b. The states with nothing to draw say the web page's words (parity slice Q9): a listed conversation with no turns, a session the
        // list does not have, and a list with nothing in it. Each in a folder of this run.
        let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-empty-\(UUID().uuidString)")
        let noTurnsID = "00000000-0000-4000-8000-00000000c9a0", unlistedID = "00000000-0000-4000-8000-00000000c9a1"
        try? FakeReaderData.write([.init(id: noTurnsID, pane: "No turns", exchanges: [])], to: emptyDir.appendingPathComponent("live"))
        try? FakeReaderData.write([], to: emptyDir.appendingPathComponent("none"))
        let sourceBeforeEmpty = reader.source
        reader.source = FolderReaderSource(folder: emptyDir.appendingPathComponent("live"))
        reader.show(session: noTurnsID)
        _ = await until(wait, 15) { reader.phase == .ready && reader.session == noTurnsID }
        c.settle(); await wait(0.4)
        report("native reader: a conversation with no turns says so", reader.notice?.lines == [NoticeWords.noTurns], "says=\(reader.notice?.lines ?? [])")
        await shot(model, "native-reader-no-turns-light.png")
        reader.show(session: unlistedID)
        _ = await until(wait, 15) { reader.phase == .missing }
        await wait(0.4)
        report("native reader: a session with no transcript says so", reader.notice?.lines == [NoticeWords.noTranscript, NoticeWords.opensLater], "says=\(reader.notice?.lines ?? [])")
        await shot(model, "native-reader-no-transcript-light.png")
        reader.source = FolderReaderSource(folder: emptyDir.appendingPathComponent("none"))
        reader.reload()
        _ = await until(wait, 15) { reader.phase == .missing && reader.conversations.isEmpty }
        await wait(0.4)
        report("native reader: with nothing listed it says the same as for an unlisted session", reader.notice?.lines == [NoticeWords.noTranscript, NoticeWords.opensLater], "says=\(reader.notice?.lines ?? [])")
        await shot(model, "native-reader-nothing-listed-light.png")
        reader.source = sourceBeforeEmpty
        try? FileManager.default.removeItem(at: emptyDir)
        reader.show(session: FakeReaderData.fixtureSessions[0])
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FakeReaderData.fixtureSessions[0] }

        // 5. A conversation of 3,009 turns: cold open (no cache), then warm (from the cache).
        let turns = Int(ProcessInfo.processInfo.environment["CONN_NATIVE_READER_CHECK_TURNS"] ?? "") ?? 3009
        let bigID = "00000000-0000-4000-8000-00000000c3k0"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-check-\(getpid())")   // one per run: another checkout's check writes its own
        // A reply longer than 90 words folds its tables away, so the replies with a table are given a word count at the fold's limit and show whole:
        // the sweep below keeps going through every table, as it did before the folds existed.
        var bigExchanges = FakeReaderData.tablesNeverFold(FakeReaderData.exchanges(id: bigID, turns: turns, seed: 7))
        func writeBig() {
            try? FakeReaderData.write([
                .init(id: FakeReaderData.fixtureSessions[0], pane: "Shapes", exchanges: FakeReaderData.fixtureExchanges(id: FakeReaderData.fixtureSessions[0])),
                .init(id: bigID, pane: "Long conversation", exchanges: bigExchanges)], to: folder)
        }
        writeBig()
        let savedSource = reader.source
        reader.source = FolderReaderSource(folder: folder)
        let memBefore = footprintMB()
        let writesBefore = reader.cacheWrites
        // A cold open: the scripted launch's cache folder is reused between runs, so this conversation's file is taken away first.
        if let dir = reader.cacheDir { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(bigID).turns")) }
        reader.show(session: bigID)
        _ = await until(wait, 120) { reader.phase == .ready && reader.whole && reader.turnCount == turns }
        let cold = reader.stats
        report("native reader: a never-opened \(turns)-turn conversation shows its newest turns first, then every turn",
               reader.turnCount == turns && (cold.firstPaint ?? 99) < 3 && cold.wholePaint != nil,
               "first=\(ms(cold.firstPaint)) whole=\(ms(cold.wholePaint)) built=\(cold.built) cached=\(cold.cached) tables=\(c.tableCount) memory \(Int(memBefore)) to \(Int(footprintMB())) MB")
        // The cache file is written in the background. Wait for this conversation's own file, not for the writes counter: a conversation opened a moment
        // before (the chrome one) can finish its own write after the counter was read, which made this step reload before the file was there.
        let bigCacheFile = reader.cacheDir?.appendingPathComponent("\(bigID).turns")
        _ = await until(wait, 60) { bigCacheFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? (reader.cacheWrites > writesBefore) }
        reader.reload()
        _ = await until(wait, 60) { reader.phase == .ready && reader.whole && reader.turnCount == turns }
        let warm = reader.stats
        report("native reader: from the build cache the whole conversation opens in under 2 s",
               warm.cached == turns && warm.built == 0 && (warm.wholePaint ?? 99) < 2,
               "whole=\(ms(warm.wholePaint)) first=\(ms(warm.firstPaint)) cached=\(warm.cached) built=\(warm.built)")

        // 6. A pin to a turn brings it into view.
        let pinned = FakeReaderData.uid(bigID, 1234)
        reader.show(session: bigID, message: pinned)
        await wait(0.5)
        let vis = c.visibleTurns()
        report("native reader: a pin to a turn brings that turn into the window", vis?.contains(1234) == true, "visible=\(vis.map { "\($0.lowerBound)...\($0.upperBound)" } ?? "none")")

        // 7. A sweep through every table: the pool, not TextKit, holds the tables, and memory stays bounded.
        let madeBefore = TablePool.made
        var drawn = 0
        var undrawn: [String] = []
        var peak = footprintMB()
        let sweepStart = footprintMB()
        for i in 0..<c.tableCount {
            autoreleasepool { c.scrollToTable(i); c.settle() }
            await wait(0.001)
            if i == 3 { await shot(model, "native-reader-sweep-table-light.png") }
            if c.tableIsDrawn(i) { drawn += 1 } else if undrawn.count < 6 { undrawn.append("\(i):\(c.tableInViewport(i) ? "in" : "out")") }
            if i % 100 == 0 { peak = max(peak, footprintMB()) }
        }
        await wait(0.5)
        peak = max(peak, footprintMB())
        report("native reader: a sweep through every table keeps a few pooled hosts and memory bounded",
               TablePool.made - madeBefore <= 8 && drawn == c.tableCount && peak - sweepStart < 800,
               "tables=\(c.tableCount) drawnWhenScrolledTo=\(drawn) notDrawn=\(undrawn.joined(separator: ",")) hostsMade=\(TablePool.made - madeBefore) lentNow=\(TablePool.lent) memory \(Int(sweepStart)) to peak \(Int(peak)) MB")

        // 8. A new turn while reading above it: nothing on screen moves. 9. At the end: the end is followed.
        let watched = FakeReaderData.uid(bigID, turns / 2)
        c.scrollToTurn(uid: watched)
        await wait(0.5)
        let yBefore = c.scrollY, topBefore = c.turnTop(uid: watched) ?? .nan
        bigExchanges += FakeReaderData.exchanges(id: bigID, turns: 1, seed: 99, from: turns)
        writeBig()
        // The view's own 2-second poll may be the one that takes the turn: wait for it either way.
        await reader.pollOnce()
        _ = await until(wait, 10) { reader.turnCount == turns + 1 }
        await wait(0.5)
        let topAfter = c.turnTop(uid: watched) ?? .nan
        report("native reader: a new turn while scrolled up appends with no jump", reader.turnCount == turns + 1 && abs(topAfter - topBefore) < 1,
               "turns=\(reader.turnCount) scrollY \(Int(yBefore)) to \(Int(c.scrollY)) turn \(turns / 2) top \(Int(topBefore)) to \(Int(topAfter)) pt from the window's top")
        c.scrollToBottom(); c.settle()
        await wait(0.5)
        bigExchanges += FakeReaderData.exchanges(id: bigID, turns: 1, seed: 98, from: turns + 1)
        writeBig()
        let t0 = Date()
        await reader.pollOnce()
        _ = await until(wait, 10) { reader.turnCount == turns + 2 }
        let applied = Date().timeIntervalSince(t0)
        c.settle()
        await wait(0.5)
        report("native reader: a new turn at the end is followed", reader.turnCount == turns + 2 && c.isAtBottom && c.visibleTurns()?.contains(turns + 1) == true,
               "turns=\(reader.turnCount) atBottom=\(c.isAtBottom) visible=\(c.visibleTurns().map { "\($0.lowerBound)...\($0.upperBound)" } ?? "none") poll+apply=\(ms(applied))")
        await shot(model, "native-reader-long-light.png")

        // 10. A fold in the long conversation: one turn is built again and put in place, timed; what is open stays open across a live update.
        var foldTurn: Int? = nil
        for n in stride(from: turns - 1, through: max(0, turns - 600), by: -1) where c.turnText(FakeReaderData.uid(bigID, n)).contains("Show full reply (") { foldTurn = n; break }
        if let n = foldTurn {
            let uid = FakeReaderData.uid(bigID, n)
            c.scrollToTurn(uid: uid); c.settle(); await wait(0.3)
            let before = c.length
            let t1 = Date()
            let ok = c.activate(link: "conn-reader:toggle?k=reply", atOffset: c.offset(ofLink: "conn-reader:toggle?k=reply", inTurn: uid) ?? 0)
            c.settle()
            let foldMs = Date().timeIntervalSince(t1)
            bigExchanges += FakeReaderData.exchanges(id: bigID, turns: 1, seed: 97, from: turns + 2)
            writeBig()
            await reader.pollOnce()
            _ = await until(wait, 10) { reader.turnCount == turns + 3 }
            report("native reader chrome: one fold in a \(turns)-turn conversation opens in place, quickly, and stays open across a live update",
                   ok && c.length != before && reader.openKeys(of: uid) == ["reply"] && c.turnText(uid).contains("Show less") && foldMs < 1.0 && reader.turnCount == turns + 3,
                   "turn \(n) changed by \(c.length - before) chars in \(ms(foldMs)); after a live turn: open=\(reader.openKeys(of: uid)) turns=\(reader.turnCount)")
        } else {
            report("native reader chrome: one fold in a long conversation opens in place and stays open across a live update", false, "no folded reply among the newest 600 turns")
        }

        // Back as it was. The run's own folders go: the long conversation's files and this process's build cache.
        reader.source = savedSource
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        await wait(0.3)
        try? FileManager.default.removeItem(at: folder)
        if let dir = reader.cacheDir { try? FileManager.default.removeItem(at: dir) }
    }
}
