// `--ui-check` steps for slice C3, the native reader's marks (pins, hidden parts, the read-later queue). Everything runs in this process on made-up
// conversations and an in-memory stand-in for the reader's stores (`FixtureMarks`): nothing is read from or sent to a reader, and no route of the
// real reader is called. A click is made through `activate(link:atOffset:)`, the function a click on the text ends in (a SwiftUI button cannot be
// pressed in a scripted launch: the panels' buttons call the model functions these steps call).
//   CONN_UI_CHECK_ONLY=native-reader-marks ./run.sh --fixture --native-reader --ui-check
//   CONN_UI_CHECK_SHOT_DIR=<folder>                 pictures of the text and of each panel, light and dark
//   CONN_NATIVE_READER_CHECK_TURNS=<n>              the long conversation of the last step (default 3009)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderMarksCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// Whole points, or "none" for a turn that is not in the text (a number that is not finite never reaches `Int`).
    private static func pt(_ v: CGFloat) -> String { v.isFinite ? String(Int(v)) : "none" }

    private static func load() -> String {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) > 0 ? String(format: "%.1f", l[0]) : "?"
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's marks (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader, c = reader.controller, marks = reader.marks
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, backend: marks.backend, writer: reader.writer, source: reader.source, seconds: marks.noticeSeconds)
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        if let agent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) { model.select(agent.id) }
        defer {
            marks.backend = saved.backend; reader.writer = saved.writer; reader.source = saved.source; marks.noticeSeconds = saved.seconds
            marks.setShowHidden(false); marks.closePanel(); marks.dismissNotice()
            model.appearance = saved.appearance
            model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab
        }

        // The stand-in store of this run, seeded as a fixture launch's: 3 pins and a label, 2 hidden parts and 2 queued replies on the marks conversation.
        let store = FakeReaderData.marksSeeded()
        marks.backend = store
        marks.noticeSeconds = 60
        let session = FakeReaderData.marksSession
        func uid(_ n: Int) -> String { FakeReaderData.uid(session, n) }
        func text(_ n: Int) -> String { TurnTextMaker.plain(c.turnText(uid(n))) }
        func lines(_ n: Int) -> [String] { text(n).components(separatedBy: "\n") }
        func replyLine(_ n: Int) -> String { lines(n).first { $0.hasSuffix(" Reply") } ?? "" }   // the card's header line (slice Q3)
        func click(_ link: String, turn n: Int) -> Bool {
            guard let at = c.offset(ofLink: link, inTurn: uid(n)) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        let pinReply = "conn-reader:turn?a=pin&v=reply", hideIn = "conn-reader:turn?a=hide&v=in", queueReply = "conn-reader:turn?a=queue&v=reply"
        let exchanges = FakeReaderData.marksExchanges(id: session)
        func message(_ n: Int) -> String { (exchanges[n]["input"] as? String) ?? "?" }

        // 1. The conversation opens with its marks drawn.
        // The column shows the selected agent's conversation first; this check's conversation is shown after that has settled.
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FakeReaderData.fixtureSessions[0] }
        reader.show(session: session)
        let t1 = await NativeReaderCheck.until(wait, 30) { reader.phase == .ready && reader.whole && reader.session == session && reader.entry?.id == session && reader.turnCount == 12 && marks.loaded }
        c.settle(); await wait(0.4)
        report("native reader marks: the conversation opens with its marks drawn (Pinned on the pinned, Done on the queued, the hidden left out)",
               reader.turnCount == 12 && marks.pinsHere.count == 3 && marks.hiddenHere.count == 2 && marks.queueHere.count == 2
                   && replyLine(1).contains("Pinned") && lines(3)[0].contains("Pinned") && replyLine(5).contains("Pinned") && replyLine(4).contains(" Done ") && replyLine(6).contains(" Done ")
                   && !text(7).contains(message(7)) && !text(8).contains("Marks turn 8") && replyLine(2).hasSuffix("Queue Pin Hide Reply") && lines(2)[0].hasSuffix(" Pin Hide"),
               "pins=\(marks.pinsHere.count) hidden=\(marks.hiddenHere.count) queued=\(marks.queueHere.count) after \(String(format: "%.1f", t1)) s; turn 2: \(lines(2)[0]) / \(replyLine(2))")
        c.scrollToTurn(uid: uid(1)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-marks-text-light.png")

        // The header's Hidden: a press shows the hidden parts where they are, and a second press leaves them out. It opens no panel.
        func hiddenPill() -> HeaderPill? { HeaderRules.pills(reader.headerPillState).first { $0.kind == .hidden } }
        reader.press(.hidden)
        c.settle(); await wait(0.3)
        let onShow = text(7).contains(message(7)) && lines(7)[0].hasSuffix("Show again") && replyLine(8).contains("Show again") && marks.panel == nil
            && hiddenPill()?.pressed == true && hiddenPill()?.help == "Hide the hidden messages again"
        reader.press(.hidden)
        c.settle(); await wait(0.3)
        let leftOut = !text(7).contains(message(7)) && !text(8).contains("Marks turn 8") && hiddenPill()?.pressed == false
        report("native reader marks: the header's Hidden shows the hidden parts in place, each with Show again, and a second press leaves them out",
               onShow && leftOut, "onShow=\(onShow) leftOut=\(leftOut)")

        // 2. Pin then unpin a reply: the label flips, the store holds the op, the text changes, the window's top line does not move.
        c.scrollToTurn(uid: uid(2)); c.settle(); await wait(0.3)
        let top2 = c.turnTop(uid: uid(2)) ?? .nan, top3 = c.turnTop(uid: uid(3)) ?? .nan
        let lengthBefore = c.length
        let pinned = click(pinReply, turn: 2)
        _ = await NativeReaderCheck.until(wait, 5) { marks.pinsHere.count == 4 }
        c.settle(); await wait(0.3)
        let writesAfterPin = await store.writes[.pin] ?? 0
        let top2After = c.turnTop(uid: uid(2)) ?? .nan
        report("native reader marks: Pin on a reply changes its button to Pinned, reaches the store and leaves the top line where it was",
               pinned && marks.pinsHere.count == 4 && replyLine(2).contains("Pinned") && writesAfterPin == 1 && reader.openKeys(of: uid(2)) == ["pinned:reply"] && abs(top2After - top2) < 1 && c.length != lengthBefore,
               "writes=\(writesAfterPin) top \(pt(top2)) to \(pt(top2After)) pt; turn 3's top was \(pt(top3)) and is \(pt(c.turnTop(uid: uid(3)) ?? .nan)) pt")
        let unpinned = click(pinReply, turn: 2)
        _ = await NativeReaderCheck.until(wait, 5) { marks.pinsHere.count == 3 }
        c.settle(); await wait(0.2)
        report("native reader marks: Unpin takes it off again and the text is what it was", unpinned && marks.pinsHere.count == 3 && replyLine(2).hasSuffix("Queue Pin Hide Reply") && c.length == lengthBefore && reader.openKeys(of: uid(2)).isEmpty,
               "length \(lengthBefore) to \(c.length)")

        // 3. Hide a message: it is not drawn, the seam the jumps will read says so, "show hidden" draws it muted with Show again, and Show again brings it back.
        let words = message(11)
        let hid = click(hideIn, turn: 11)
        _ = await NativeReaderCheck.until(wait, 5) { marks.hiddenHere.count == 3 }
        c.settle(); await wait(0.2)
        let gone = !text(11).contains(words) && reader.isHidden(uid(11), "message") && !reader.isHidden(uid(11), "reply") && !text(11).contains("You  ")   // no bubble, no name: the card stays
        marks.setShowHidden(true)
        c.settle(); await wait(0.3)
        let start = c.turnStart(uid(11)) ?? 0
        let wordsAt = start + (c.turnText(uid(11)) as NSString).range(of: words).location
        let colour = wordsAt >= start ? c.storage.attribute(.foregroundColor, at: wordsAt, effectiveRange: nil) as? NSColor : nil
        report("native reader marks: Hide leaves a message out, and with the hidden shown it is drawn muted with its own Show again",
               hid && gone && text(11).contains(words) && lines(11)[0].hasSuffix("Show again") && NativeReaderTokensCheck.isToken(colour, "muted") && !reader.isHidden(uid(11), "message"),
               "hidden=\(marks.hiddenHere.count) hiddenInJumps=\(gone) mutedColour=\(NativeReaderTokensCheck.isToken(colour, "muted")) header=\(lines(11)[0])")
        c.scrollToTurn(uid: uid(11)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-marks-hidden-shown-light.png")
        let shown = click(hideIn, turn: 11)
        _ = await NativeReaderCheck.until(wait, 5) { marks.hiddenHere.count == 2 }
        marks.setShowHidden(false)
        c.settle(); await wait(0.2)
        // The offsets moved when the other hidden parts were left out again: find the words where they are now.
        func colourOfWords() -> NSColor? {
            let at = (c.turnStart(uid(11)) ?? 0) + (c.turnText(uid(11)) as NSString).range(of: words).location
            return at < c.storage.length ? c.storage.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor : nil
        }
        let plain = colourOfWords()
        marks.setShowHidden(true); c.settle()
        let back = colourOfWords()
        marks.setShowHidden(false)
        report("native reader marks: Show again brings the message back in the body's own colour", shown && marks.hiddenHere.count == 2 && text(11).contains(words) && NativeReaderTokensCheck.isToken(back, "ink") && NativeReaderTokensCheck.isToken(plain, "ink") && lines(11)[0].hasSuffix(" Pin Hide"),
               "hidden=\(marks.hiddenHere.count) colour=\(NativeReaderTokensCheck.isToken(back, "ink") ? "ink" : "other")")

        // 4. Queue a reply and mark it Done.
        let queuedIt = click(queueReply, turn: 2)
        _ = await NativeReaderCheck.until(wait, 5) { marks.queueHere.count == 3 }
        c.settle(); await wait(0.2)
        let onQueue = marks.queueHere.map(\.key) == [2, 4, 6].map { MarksStore.key(uid($0), .reply) }
        let labelDone = replyLine(2).contains(" Done ")
        let doneIt = click(queueReply, turn: 2)
        _ = await NativeReaderCheck.until(wait, 5) { marks.queueHere.count == 2 }
        c.settle(); await wait(0.2)
        report("native reader marks: Queue sets a reply aside (oldest first) and Done takes it off, saying how many are left",
               queuedIt && onQueue && labelDone && doneIt && marks.queueHere.count == 2 && replyLine(2).hasSuffix("Queue Pin Hide Reply") && marks.notice?.text == "Done \u{00B7} 2 left" && marks.notice?.undoLabel == "Undo",
               "queue=\(marks.queueHere.count) notice=\(marks.notice?.text ?? "none")")

        // 5. A pin's label is one line of at most 80 characters.
        let key = MarksStore.key(uid(5), .reply)
        let fifth = marks.store.pins.first { $0.key == key }
        var saved80 = false
        if let fifth { saved80 = await marks.describe(fifth, "  A label\nover two lines " + String(repeating: "x", count: 120)) }
        let label = marks.store.pins.first { $0.key == key }?.description ?? ""
        report("native reader marks: a pin's description is cut to one line of 80 characters", saved80 && label.count == 80 && !label.contains("\n") && label.hasPrefix("A label over two lines"), "length=\(label.count)")

        // 5b. The reply's Sheet button (slice Q9): the asking reply has it, the panel marks the reply and takes the mark off. The marks stay in memory.
        let savedSheets = reader.sheetFix.backend
        reader.sheetFix.backend = FixtureSheetFlags()
        c.scrollToTurn(uid: uid(10)); c.settle(); await wait(0.3)
        let sheetOpened = click("conn-reader:turn?a=flag-sheet&v=none", turn: 10)
        _ = await NativeReaderCheck.until(wait, 5) { reader.sheetFix.panel != nil }
        let unmarked = reader.sheetFix.panel?.line
        await reader.sheetFix.setMarked(true)
        let marked = reader.sheetFix.panel?.marked == true && reader.openKeys(of: uid(10)).contains("flagged:reply")
        await wait(0.5)
        await shot(model, "native-reader-marks-sheet-light.png")
        await reader.sheetFix.setMarked(false)
        report("native reader marks: an asking reply's Sheet opens its panel, which marks the reply and clears the mark",
               sheetOpened && unmarked == "Not marked. It has no answer sheet." && marked && reader.sheetFix.panel?.marked == false && !reader.openKeys(of: uid(10)).contains("flagged:reply"),
               "clicked=\(sheetOpened) line=\(unmarked ?? "none") marked=\(marked)")
        reader.sheetFix.closePanel()
        reader.sheetFix.backend = savedSheets

        // 6. The panels, in both appearances.
        for (name, panel) in [("pins", MarksModel.Panel.pins), ("queue", .queue)] {
            marks.togglePanel(panel)
            await wait(0.5)
            await shot(model, "native-reader-marks-\(name)-light.png")
        }
        marks.togglePanel(.pins)
        marks.pinsOfEveryConversation = true
        await wait(0.4)
        await shot(model, "native-reader-marks-pins-all-light.png")
        report("native reader marks: each header button opens its panel and a second press closes it", marks.panel == .pins && { marks.togglePanel(.pins); return marks.panel == nil }(), "panel=\(String(describing: marks.panel))")
        marks.pinsOfEveryConversation = false
        model.appearance = .dark; await wait(0.6)
        for (name, panel) in [("pins", MarksModel.Panel.pins), ("queue", .queue)] {
            marks.togglePanel(panel)
            await wait(0.5)
            await shot(model, "native-reader-marks-\(name)-dark.png")
        }
        marks.closePanel()
        c.scrollToTurn(uid: uid(1)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-marks-text-dark.png")
        model.appearance = saved.appearance; await wait(0.3)

        // 7. A pin in another conversation opens that conversation at the turn.
        let other = FakeReaderData.fixtureSessions[1]
        let farPin = marks.store.pins.first { $0.conv == other }
        if let farPin { marks.open(farPin) }
        _ = await NativeReaderCheck.until(wait, 15) { reader.entry?.id == other && reader.phase == .ready && reader.whole }
        c.settle(); await wait(0.3)
        let farTop = c.turnTop(uid: FakeReaderData.uid(other, 30)) ?? .nan
        report("native reader marks: a pin in another conversation opens that conversation at the turn", farPin != nil && reader.entry?.id == other && !reader.pinMissed && abs(farTop) < 40,
               "conversation=\(reader.entry?.id.prefix(8) ?? "none") turn 30's top \(pt(farTop)) pt")
        reader.show(session: session)
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session }
        let returned = reader.phase == .ready && reader.whole && reader.session == session

        // 8. Writes off: every control says so and nothing is sent.
        let writesBefore = await store.writes[.pin] ?? 0
        marks.backend = nil; reader.writer = nil
        c.scrollToTurn(uid: uid(2)); c.settle()
        let offClick = click(pinReply, turn: 2)
        _ = await NativeReaderCheck.until(wait, 5) { marks.notice?.text == MarksModel.writesOffText }
        report("native reader marks: with writes off a button says why and sends nothing", returned && offClick && !marks.canWrite && marks.notice?.text == MarksModel.writesOffText && marks.notice?.isError == true && marks.pinsHere.count == 3 && replyLine(2).hasSuffix("Queue Pin Hide Reply"),
               "returned=\(returned) conversation=\(reader.session?.prefix(8) ?? "none") clicked=\(offClick) canWrite=\(marks.canWrite) notice=\(marks.notice?.text ?? "none")")
        await shot(model, "native-reader-marks-writes-off-light.png")
        marks.backend = store; reader.writer = saved.writer
        marks.dismissNotice()
        let writesAfter = await store.writes[.pin] ?? 0
        report("native reader marks: nothing reached the store while writes were off", writesAfter == writesBefore, "pin writes \(writesBefore) to \(writesAfter)")

        // 9. A mark on a long conversation does not move the window's top line (the risk the plan names: TextKit 2's estimated heights).
        let turns = Int(ProcessInfo.processInfo.environment["CONN_NATIVE_READER_CHECK_TURNS"] ?? "") ?? 3009
        let longID = "mark0long-0000-4000-8000-000000000006"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-marks-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: dir)
            if let d = reader.cacheDir { try? FileManager.default.removeItem(at: d.appendingPathComponent("\(longID).turns")) }
        }
        let long = await Task.detached { FakeReaderData.tablesNeverFold(FakeReaderData.exchanges(id: longID, turns: turns, seed: 7)) }.value
        try? FakeReaderData.write([.init(id: longID, pane: "Long marks", exchanges: long)], to: dir)
        reader.source = FolderReaderSource(folder: dir)
        // Sixty parts hidden in the middle of it, for the cost of showing them all at once.
        let farHidden = (0..<60).map { Mark(key: MarksStore.key(FakeReaderData.uid(longID, turns / 2 + 100 + $0), .reply), conv: longID, at: 1, stamp: 2) }
        marks.backend = FixtureMarks(hidden: farHidden)
        let loadBefore = load()
        reader.show(session: longID)
        _ = await NativeReaderCheck.until(wait, 180) { reader.phase == .ready && reader.whole && reader.session == longID && marks.loaded }
        let mid = turns / 2
        func lu(_ n: Int) -> String { FakeReaderData.uid(longID, n) }
        c.scrollToTurn(uid: lu(mid)); c.settle(); await wait(0.5); c.settle()
        let tops = [mid - 1, mid, mid + 1].map { c.turnTop(uid: lu($0)) ?? .nan }
        // In and below the window: a pin on the turn at the top, a hide of the next one's message, a queued reply below.
        let startPin = Date()
        await marks.toggle(.pin, uid: lu(mid), part: .reply)
        await marks.toggle(.hide, uid: lu(mid + 2), part: .message)
        await marks.toggle(.queue, uid: lu(mid + 30), part: .reply)
        let pinMs = Date().timeIntervalSince(startPin) * 1000
        c.settle(); await wait(0.5); c.settle()
        let after = [mid - 1, mid, mid + 1].map { c.turnTop(uid: lu($0)) ?? .nan }
        // The turn that holds the window's top line is the first of the three (it starts above the window); the two below it move by what TextKit's
        // layout of that turn corrects, which is not the top line moving.
        let moved = abs(tops[0] - after[0])
        report("native reader marks: three marks in and below the window of a \(turns)-turn conversation leave the window's top line where it was",
               reader.whole && reader.turnCount == turns && marks.store.pins.count == 1 && marks.hiddenHere.count == 61 && marks.queueHere.count == 1 && moved < 1.5,
               "tops \(tops.map { pt($0) }) to \(after.map { pt($0) }); turns=\(reader.turnCount) three changes in \(String(format: "%.0f", pinMs)) ms, the turn at the top line moved \(String(format: "%.1f", moved)) pt, load \(loadBefore) then \(load())")
        // Far above the window (a mark that arrives from another device): the text under the window's top line stays where it was, after TextKit 2
        // has settled the heights it only estimated for the turns above the window (ROADMAP N180).
        let topsAbove = [mid, mid + 1].map { c.turnTop(uid: lu($0)) ?? .nan }
        await marks.toggle(.pin, uid: lu(mid - 40), part: .reply)
        await marks.toggle(.hide, uid: lu(mid - 2), part: .message)
        c.settle(); await wait(1.3); c.settle()  // the put-back goes on for a second
        let afterAbove = [mid, mid + 1].map { c.turnTop(uid: lu($0)) ?? .nan }
        let movedAbove = zip(topsAbove, afterAbove).map { abs($0 - $1) }.max() ?? .nan
        report("native reader marks: marks far above the window leave the text under its top line where it was", marks.store.pins.count == 2 && movedAbove < 1.5,
               "two changes 40 turns above: tops \(topsAbove.map { pt($0) }) to \(afterAbove.map { pt($0) }), moved \(String(format: "%.1f", movedAbove)) pt")
        // Showing sixty hidden parts at once rebuilds sixty turns in place: how long, and does the top line stay.
        let before = c.turnTop(uid: lu(mid)) ?? .nan
        let startShow = Date()
        marks.setShowHidden(true)
        let showMs = Date().timeIntervalSince(startShow) * 1000
        c.settle(); await wait(0.4); c.settle()
        let shownTop = c.turnTop(uid: lu(mid)) ?? .nan
        let drawn = TurnTextMaker.plain(c.turnText(lu(turns / 2 + 100))).contains("Show again")
        marks.setShowHidden(false)
        c.settle(); await wait(0.3)
        report("native reader marks: showing sixty hidden parts at once rebuilds them in place and the top line stays", drawn && abs(shownTop - before) < 1.5 && !TurnTextMaker.plain(c.turnText(lu(turns / 2 + 100))).contains("Show again"),
               "sixty turns rebuilt in \(String(format: "%.0f", showMs)) ms, top line moved \(String(format: "%.1f", abs(shownTop - before))) pt, load \(load())")
    }
}
