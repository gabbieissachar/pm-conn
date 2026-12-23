// `--ui-check` steps for the native reader's answer sheet (slice D4, README "The native reader", *The answer sheet*):
//   CONN_UI_CHECK_ONLY=native-reader-sheet CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --native-reader --ui-check
//   CONN_UI_CHECK_SHOT_DIR=<folder>     pictures of the sheet, light and dark
// Everything runs in this process on the made-up "Answer sheet" conversation (`FakeReaderData+Sheet.swift`: five asking replies and their `a/` objects). Every send goes to a
// recording stand-in (`FixtureSender`): no pane, no reader route and no network is ever reached, and a step asserts that the launch's own sender is not the HTTP one. Copy goes to
// a pasteboard of this check's own, and a step asserts that the owner's clipboard was not touched. A button cannot be pressed through an accessibility lookup in a headless launch,
// so the steps call what each button calls on the model, and the real presses are the hand check.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderSheetCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    struct Blocked: SendGate {
        func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's answer sheet (made-up conversations only; run with --fixture)"); return }
        let reader = model.nativeReader
        let c = reader.controller
        let sheet = reader.answerSheet
        let session = FakeReaderData.sheetSession
        func u(_ n: Int) -> String { FakeReaderData.sheetTurnID(n) }
        func link(_ n: Int) -> String { "conn-reader:turn?a=sheet&v=\(FakeReaderData.sheetID(n))" }
        func replyLine(_ n: Int) -> String { TurnTextMaker.plain(c.turnText(u(n))).components(separatedBy: "\n").first { $0.hasPrefix("Answer") } ?? "" }   // the button under the box (slice Q3)
        func click(turn n: Int) -> Bool {
            guard let at = c.offset(ofLink: link(n), inTurn: u(n)) else { return false }
            return c.activate(link: link(n), atOffset: at)
        }
        func opened(_ n: Int) async -> Bool {
            sheet.close()
            let ok = click(turn: n)
            _ = await NativeReaderCheck.until(wait, 10) { sheet.phase == .ready }
            await wait(0.4)
            return ok && sheet.phase == .ready && sheet.openID == FakeReaderData.sheetID(n)
        }
        func keys(_ q: AnswerSheet?) -> [String] { q?.cards.map(\.key) ?? [] }

        // The owner's clipboard is not used: Copy writes to a pasteboard of this check's own.
        let board = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.native-reader-sheet.\(UUID().uuidString)"))
        let general = NSPasteboard.general.changeCount
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, bar: reader.bar, source: reader.source, board: c.codePasteboard)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-sheet-\(UUID().uuidString)")
        defer {
            sheet.close()
            reader.bar = saved.bar; reader.source = saved.source; c.codePasteboard = saved.board
            model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab; model.appearance = saved.appearance
            try? FileManager.default.removeItem(at: dir)
        }

        // 1. The launch's own bar sends to the recording stand-in, never to the reader's route.
        report("native reader sheet: a fixture launch sends to the recording stand-in, not the reader's route", saved.bar?.sender is FixtureSender && !(saved.bar?.sender is HTTPReaderSender), "sender=\(saved.bar?.sender.map { "\(type(of: $0))" } ?? "none")")

        // 2. The made-up conversation, a bar of this check's own, the reader on screen.
        model.nativeReaderOn = true
        model.appearance = .light
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        // Choosing an agent pins the column to its conversation 0.35 s later (`AppModel.pinReader`, debounced): let that happen first.
        if let first = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) { model.select(first.id) }
        await wait(0.9)
        do { try FakeReaderData.write([FakeReaderData.sheetConversation()], to: dir.appendingPathComponent("live")) } catch { report("native reader sheet: the made-up conversation is written", false, "\(error)"); return }
        reader.source = FolderReaderSource(folder: dir.appendingPathComponent("live"))
        c.codePasteboard = board
        let sent = FixtureSender()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        reader.bar = bar
        // The picks of an earlier run must not be this run's: the sheet keeps its picks in memory for the rest of this launch.
        sheet.useStorage(MemoryDraftStorage())
        reader.show(session: session)
        let took = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session && reader.turnCount == 5 }
        c.settle(); await wait(0.5)
        report("native reader sheet: the Answer sheet conversation opens", reader.phase == .ready && reader.turnCount == 5, "phase=\(reader.phase) turns=\(reader.turnCount) after=\(String(format: "%.1f", took)) s")
        guard reader.turnCount == 5 else { return }

        // 3. The link is on every turn that has a sheet, in the words of its state; a click opens the native sheet and no page.
        report("native reader sheet: each reply has its link, Answer sheet on an open ask and Answered, open the answer sheet on a settled one",
               (0..<5).allSatisfy { c.offset(ofLink: link($0), inTurn: u($0)) != nil } && replyLine(0).hasSuffix("Answer sheet \u{2192}") && replyLine(2).hasSuffix("Answered \u{00B7} open the answer sheet"), "reply0=\(replyLine(0)) reply2=\(replyLine(2))")
        let opened0 = await opened(0)
        let release = sheet.current
        report("native reader sheet: a click on the link opens the native sheet of that reply, with its cards in the reply's order and the conversation's five sheets in the picker, newest first",
               opened0 && keys(release) == (1...7).map { "R\($0)" } && sheet.sheets.map(\.id) == (0..<5).reversed().map(FakeReaderData.sheetID) && sheet.meta.hasPrefix("Answer sheet \u{00B7} asked "), "keys=\(keys(release)) ids=\(sheet.sheets.count) meta=\(sheet.meta)")
        c.settle()
        await shot(model, "native-reader-sheet-open-light.png")

        // 4. Fill recommended picks the starred choice of each open card with none, and only those.
        sheet.fill()
        let filled = ["R1": "now", "R2": "lead", "R4": "both", "R6": "yes", "R7": "staged"]
        report("native reader sheet: Fill recommended picks the starred choice of each card that has one, and leaves R3 (none starred) and R5 (no choices) alone",
               sheet.picks == filled && sheet.fillKeys.isEmpty && sheet.countText == "5 of 7 answered. R3 and R5 are left out of what Send types.", "picks=\(sheet.picks) count=\(sheet.countText)")
        // 5. One pick and a custom answer with a semicolon and a line break: the line carries it as the page would.
        sheet.pick("R3", "ten")
        sheet.openOwn("R5"); sheet.setOwn("R5", "first;\nsecond  third")
        let pointer = BarPointer.reply(at: FakeReaderData.sheetReplyAt(0), reply: FakeReaderData.sheetReply(0))
        let line = "R1=now;R2=lead;R3=ten;R4=both;R5=first, second third;R6=yes;R7=staged"
        report("native reader sheet: the line is the pointer then the answers in card order, and the custom answer has its semicolon and line break turned into a comma", sheet.message == pointer + line && sheet.answers == line, "message=\(sheet.message)")
        c.settle(); await wait(0.3)
        await shot(model, "native-reader-sheet-picked-light.png")

        // 6. Copy puts exactly that line on the check's own pasteboard.
        sheet.copy()
        report("native reader sheet: Copy puts the exact line on the pasteboard and says so", board.string(forType: .string) == pointer + line && sheet.copied == true, "copied=\(String(describing: sheet.copied))")

        // 7. Send types exactly that line, once; the same line is not sent again; a changed pick sends again.
        report("native reader sheet: Send is on for a line nobody sent", sheet.canSend && sheet.sendLabel == "Send" && sheet.sendReason == nil, "reason=\(sheet.sendReason ?? "none")")
        sheet.send(); sheet.send()
        _ = await NativeReaderCheck.until(wait, 10) { !sheet.isSending }
        var calls = await sent.calls
        report("native reader sheet: Send puts the exact line on the stand-in once, to the sheet's session, even with two presses", calls == [.init(session: session, text: pointer + line, images: [])] && sheet.sendLabel == "Sent" && !sheet.canSend,
               "calls=\(calls.count) label=\(sheet.sendLabel)")
        sheet.send()
        await wait(0.2)
        calls = await sent.calls
        sheet.dismissResult()
        report("native reader sheet: the same line again sends nothing, and the dock says what to do", calls.count == 1 && sheet.why?.text.contains("Change an answer to send again.") == true, "calls=\(calls.count) why=\(sheet.why?.text ?? "none")")
        await shot(model, "native-reader-sheet-sent-light.png")
        sheet.pick("R3", "all")
        sheet.send()
        _ = await NativeReaderCheck.until(wait, 10) { !sheet.isSending }
        calls = await sent.calls
        report("native reader sheet: a changed answer is another line and goes", calls.count == 2 && calls.last?.text == pointer + line.replacingOccurrences(of: "R3=ten", with: "R3=all"), "calls=\(calls.count)")

        // 8. A blocked agent and writes off turn Send off with their words; Copy still works.
        bar.gate = Blocked()
        sheet.pick("R3", "hundred")
        let blockedWhy = sheet.sendReason ?? ""
        sheet.send()
        await wait(0.2)
        await shot(model, "native-reader-sheet-blocked-light.png")
        let n = await sent.calls.count
        report("native reader sheet: a blocked agent turns Send off in the page's words and sends nothing", blockedWhy.contains("permission prompt") && !sheet.canSend && n == 2, "reason=\(blockedWhy) calls=\(n)")
        bar.gate = OpenSendGate()
        bar.sender = nil
        let off = sheet.sendReason ?? ""
        sheet.send()
        sheet.copy()
        await wait(0.2)
        await shot(model, "native-reader-sheet-writes-off-light.png")
        report("native reader sheet: with writes off the sheet reads and copies but cannot send", off.hasPrefix("Writes are off") && !sheet.canSend && board.string(forType: .string) == sheet.message, "reason=\(off)")
        bar.sender = sent

        // 9. Clear takes every pick back.
        sheet.clear()
        report("native reader sheet: Clear takes every pick back and the line with them", sheet.picks.isEmpty && sheet.message.isEmpty && sheet.countText == "0 of 7 answered", "count=\(sheet.countText)")

        // 10. A part-answered sheet: its answered cards are locked and out of the line.
        let part = await opened(1)
        sheet.fill()
        report("native reader sheet: a part-answered sheet shows what was sent, locks those cards and leaves them out of the line",
               part && sheet.banner?.text.hasPrefix("Part answered") == true && sheet.banner?.line == "S1=drop;S2=keep" && sheet.isSent(sheet.current!.cards[0]) && sheet.answers == "S3=rename;S4=move" && sheet.countText == "2 of 2 answered", "banner=\(sheet.banner?.text ?? "none") answers=\(sheet.answers)")
        c.settle(); await wait(0.3)
        await shot(model, "native-reader-sheet-part-light.png")

        // 11. An answered sheet: locked cards, no dock, and Answer again opens them.
        let answered = await opened(2)
        let finished = sheet.isFinished
        report("native reader sheet: an answered sheet is finished (the dock goes), its cards are locked, and its sent correction shows", answered && finished && !sheet.canSend && sheet.corrections.map(\.key) == ["N2"] && sheet.corrections.first?.readOnly == true && sheet.banner?.text.hasPrefix("Answered") == true,
               "finished=\(finished) corrections=\(sheet.corrections.map(\.key))")
        await shot(model, "native-reader-sheet-answered-light.png")
        sheet.answerAgain()
        sheet.pick("N1", "Quay")
        report("native reader sheet: Answer again opens the cards for new answers", !sheet.isFinished && sheet.answers == "N1=Quay" && sheet.banner?.text.hasPrefix("You answered this") == true, "answers=\(sheet.answers)")
        await shot(model, "native-reader-sheet-again-light.png")

        // 12. A typed ask and a sheet in two review groups.
        let typed = await opened(3)
        report("native reader sheet: a typed ask lists its record, its cards' gates and the answer given in chat (locked, out of the line)",
               typed && sheet.current?.typed?.sha == "5a7c91e0" && sheet.current?.cards[0].gate?.state == "open" && sheet.isSent(sheet.current!.cards[1]) && sheet.current?.cards[1].chat?.value == "night", "typed=\(sheet.current?.typed?.sha ?? "none")")
        c.settle(); await wait(0.3)
        await shot(model, "native-reader-sheet-typed-light.png")
        let groups = await opened(4)
        report("native reader sheet: a reply written in two review groups shows each group's heading above its cards, and names the calls it leaves out", groups && sheet.current?.groups.count == 2 && sheet.current?.cards.map(\.group) == [0, 0, 1, 1] && sheet.current?.leftOut == ["Z1"], "groups=\(sheet.current?.groups.count ?? 0)")
        c.settle(); await wait(0.3)
        await shot(model, "native-reader-sheet-groups-light.png")

        // 13. The original reply floats over the sheet.
        _ = await opened(0)
        sheet.replyOpen = true
        await wait(0.5)
        await shot(model, "native-reader-sheet-reply-light.png")
        report("native reader sheet: Original reply holds the reply the sheet was made from", sheet.replyOpen && sheet.current?.reply == FakeReaderData.sheetReply(0), "replyOpen=\(sheet.replyOpen)")

        // 14. The same pictures in the dark appearance.
        model.appearance = .dark; await wait(0.6)
        await shot(model, "native-reader-sheet-reply-dark.png")
        sheet.replyOpen = false; await wait(0.3)
        await shot(model, "native-reader-sheet-open-dark.png")
        _ = await opened(1); await shot(model, "native-reader-sheet-part-dark.png")
        _ = await opened(3); await shot(model, "native-reader-sheet-typed-dark.png")
        _ = await opened(2); await shot(model, "native-reader-sheet-answered-dark.png")
        model.appearance = .light; await wait(0.3)

        // 15. A rebuild while the sheet is open is taken in with the picks kept; closing keeps the picks for the next time.
        _ = await opened(0)
        sheet.pick("R1", "friday"); sheet.setOwn("R5", "typed;")
        var rebuilt = FakeReaderData.sheetQuestionnaires()
        rebuilt[0]["title"] = "Release plan, rebuilt"
        do { try FakeReaderData.write([FakeReaderData.Conversation(id: session, pane: "Answer sheet", exchanges: FakeReaderData.sheetExchanges(id: session), answerSheets: rebuilt)], to: dir.appendingPathComponent("live")) } catch { report("native reader sheet: the rebuilt files are written", false, "\(error)") }
        await reader.pollOnce()
        _ = await NativeReaderCheck.until(wait, 10) { sheet.current?.title == "Release plan, rebuilt" }
        report("native reader sheet: a rebuild is taken in with the picks and the typed words kept", sheet.current?.title == "Release plan, rebuilt" && sheet.picks["R1"] == "friday" && sheet.picks["R5"] == "typed,", "title=\(sheet.current?.title ?? "none") picks=\(sheet.picks)")
        sheet.close()
        let closed = !sheet.isOpen
        _ = await opened(0)
        report("native reader sheet: the sheet closes, and the picks are there when it opens again", closed && sheet.picks["R1"] == "friday", "closed=\(closed) picks=\(sheet.picks)")

        // 16. Another conversation takes the sheet away; the owner's clipboard was not touched; nothing reached a pane.
        reader.show(session: FakeReaderData.fixtureSessions[0])
        await wait(0.5)
        report("native reader sheet: showing another conversation closes the sheet", !sheet.isOpen, "open=\(sheet.isOpen)")
        // Anyone at the Mac can copy something meanwhile, so the count may move: what matters is that this check's line is not on the owner's clipboard.
        report("native reader sheet: the person's clipboard was not written by the sheet", NSPasteboard.general.string(forType: .string)?.hasPrefix("Re your reply at") != true, "general pasteboard change count \(general) to \(NSPasteboard.general.changeCount)")
        let total = await sent.calls.count
        report("native reader sheet: nothing reached a pane: the stand-in holds only the two lines this check sent", total == 2, "calls=\(total)")
    }
}
