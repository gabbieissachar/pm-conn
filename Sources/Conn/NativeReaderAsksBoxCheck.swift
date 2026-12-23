// `--ui-check` steps of slice C4 for the native reader (README "The native reader", *The asks box*): a reply that asks you something still open folds
// with its questions in a box above it; opening the reply takes the box away; a typed ask keeps its cards; the "Answer sheet" link opens the reader's
// sheet page (here through a stub, so no browser opens and nothing is sent); a live update that settles the ask takes the box and the link text with it.
// Everything runs in this process on the made-up "Asks box" conversation (`FakeReaderData+AsksBox.swift`); nothing is read from the reader's server.
//   CONN_UI_CHECK_ONLY=native-reader-c4 ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                           pictures of the column, light and dark
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderAsksBoxCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's asks box (made-up conversations only; run with --fixture)"); return }
        let reader = model.nativeReader
        let c = reader.controller
        let session = FakeReaderData.asksBoxSession
        let questions = FakeReaderData.asksBoxQuestions
        func u(_ n: Int) -> String { FakeReaderData.uid(session, n) }
        let toggleReply = "conn-reader:toggle?k=reply"
        func sheetLink(_ n: Int) -> String { "conn-reader:turn?a=sheet&v=\(FakeReaderData.asksBoxSheet(n))" }
        func click(_ link: String, turn n: Int) -> Bool {
            guard let at = c.offset(ofLink: link, inTurn: u(n)) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        func replyLine(_ n: Int) -> String { TurnTextMaker.plain(c.turnText(u(n))).components(separatedBy: "\n").first { $0.hasPrefix("Answer") } ?? "" }   // the button under the box (slice Q3)
        func occurrences(_ needle: String, in s: String) -> Int { s.components(separatedBy: needle).count - 1 }

        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance)
        defer {
            reader.answerSheet.close()
            model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab; model.appearance = saved.appearance
        }

        // 1. The Reader column on, then the made-up conversation of this slice.
        model.nativeReaderOn = true
        model.appearance = .light   // the "light" pictures are light whatever the Mac's own setting is (the end puts it back)
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        // Choosing an agent pins the column to its conversation 0.35 s later (`AppModel.pinReader`, debounced): let that happen first, or it takes the column
        // away from the conversation shown below once the check is under way (it did in a full run, where another agent was selected before this check).
        if let shapesAgent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) { model.select(shapesAgent.id) }
        await wait(0.9)
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole }
        reader.show(session: session)
        let took = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session && reader.turnCount == 7 }
        report("native reader asks box: the Asks box conversation opens", reader.phase == .ready && reader.turnCount == 7, "phase=\(reader.phase) turns=\(reader.turnCount) after=\(String(format: "%.1f", took)) s")
        guard reader.turnCount == 7 else { return }
        c.settle(); await wait(0.5)

        // 2. Turn 0: 200 words, three asking lines behind the fold. It is folded, and its questions sit in a box above the clipped body, in order.
        let t0 = c.turnText(u(0))
        let at = questions.map { t0.range(of: $0)?.lowerBound }
        let bodyAt = t0.range(of: "found1 ")?.lowerBound
        let inOrder = at.allSatisfy { $0 != nil } && at[0]! < at[1]! && at[1]! < at[2]! && bodyAt != nil && at[2]! < bodyAt!
        let boxes = c.askBoxFragmentCount(), codeBoxes = c.boxFragmentCount()
        report("native reader asks box: a long reply that asks is folded, and its three questions are in a box above the clipped reply",
               t0.contains("Show full reply (") && t0.contains("found1 ") && !t0.contains("after1 ") && inOrder && occurrences(questions[0], in: t0) == 1,
               "folded=\(t0.contains("Show full reply (")) questionsInOrderAboveBody=\(inOrder) chars=\(t0.count)")
        report("native reader asks box: the box is drawn by the box fragment: one for each of the three turns that have one, and no code box is among them", boxes == 3 && codeBoxes == 0, "askBoxFragments=\(boxes) codeBoxFragments=\(codeBoxes)")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-asksbox-folded-light.png")

        // 3. Find reaches a word that only the box holds, and a selection copies the box's rows as lines.
        let hits = c.search("layouts")
        report("native reader asks box: find reaches a word that only the box holds", hits.count == 1 && c.turnContaining(offset: hits[0].location) == 0, "hits=\(hits.count) turn=\(hits.first.map { String(c.turnContaining(offset: $0.location)) } ?? "none")")
        let pb = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.native-reader-asksbox.\(UUID().uuidString)"))
        let r0 = c.range(ofTurns: 0, through: 0)
        _ = c.write(r0, to: pb)
        let copied = pb.string(forType: .string) ?? ""
        pb.releaseGlobally()
        let copiedLines = copied.components(separatedBy: "\n")
        report("native reader asks box: copying the turn gives the box's rows as separate lines", questions.allSatisfy { copiedLines.contains($0) } && !copied.contains("\u{2028}"), "lines=\(copiedLines.count) hasAllQuestionsAsLines=\(questions.allSatisfy { copiedLines.contains($0) })")

        // 4. Opening the reply takes the box away on the same rebuild (the asking lines are in the body then); folding it gives the folded text back.
        let foldedLength = c.length
        let opened0 = click(toggleReply, turn: 0)
        c.settle(); await wait(0.4)
        let open0 = c.turnText(u(0))
        report("native reader asks box: opening the reply takes the box away and shows the whole reply",
               opened0 && open0.contains("after80") && open0.contains("Show less") && questions.allSatisfy { occurrences($0, in: open0) == 1 } && c.askBoxFragmentCount() == boxes - 1 && reader.openKeys(of: u(0)) == ["reply"],
               "opened=\(opened0) askBoxFragments=\(c.askBoxFragmentCount()) each question once=\(questions.allSatisfy { occurrences($0, in: open0) == 1 })")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-asksbox-open-light.png")
        _ = click(toggleReply, turn: 0)
        c.settle(); await wait(0.3)
        report("native reader asks box: folding the reply again gives the box and the folded text back, character for character", c.length == foldedLength && c.askBoxFragmentCount() == boxes && reader.openKeys(of: u(0)).isEmpty, "length \(foldedLength) to \(c.length) askBoxFragments=\(c.askBoxFragmentCount())")

        // 5. Turn 1: a typed ask with six cards and a sheet of nine: four rows and a count, and the box stays when the reply is opened.
        let t1 = c.turnText(u(1))
        let row1 = "E1 Which option 1 do you want for the cart? - recommended: take option 1"
        report("native reader asks box: a typed ask lists four cards with their recommended answers and counts the rest",
               t1.contains(row1) && t1.contains("E4 Which option 4 do you want for the branch?") && !t1.contains("E5") && t1.contains("and 5 more in the answer sheet"), "chars=\(t1.count)")
        c.scrollToTurn(uid: u(1)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-asksbox-typed-light.png")
        _ = click(toggleReply, turn: 1)
        c.settle(); await wait(0.4)
        let t1open = c.turnText(u(1))
        report("native reader asks box: a typed ask keeps its box above the body when its reply is opened", t1open.contains("typed120") && t1open.contains(row1) && t1open.contains("Show less") && c.askBoxFragmentCount() == boxes, "askBoxFragments=\(c.askBoxFragmentCount()) of \(boxes)")
        _ = click(toggleReply, turn: 1)
        c.settle()

        // 6. The other turns: cards without a count (turn 4, and its box goes when opened), a settled ask, the first two lines only, a bare ask, a short ask.
        let t4 = c.turnText(u(4))
        let threeRows = (1...3).allSatisfy { t4.contains("E\($0) Which option \($0)") } && !t4.contains("E4") && !t4.contains("more in the answer sheet")
        _ = click(toggleReply, turn: 4)
        c.settle(); await wait(0.3)
        report("native reader asks box: three cards are three rows with no count, and the box goes when the reply is opened", threeRows && c.askBoxFragmentCount() == boxes - 1 && c.turnText(u(4)).contains("cards110"), "threeRows=\(threeRows) askBoxFragments=\(c.askBoxFragmentCount())")
        _ = click(toggleReply, turn: 4)
        c.settle()
        let t2 = c.turnText(u(2)), t3 = c.turnText(u(3)), t5 = c.turnText(u(5)), t6 = c.turnText(u(6))
        report("native reader asks box: a settled ask, an ask whose lines are the first two, a bare ask and a short ask have no box, and all but the short one fold",
               t2.contains("Show full reply (") && t3.contains("Show full reply (") && t3.contains("Which one do you want?") && !t3.contains("plain120") && t5.contains("Show full reply (") && !t5.contains("Which of the two should I take?") && !t6.contains("Show full") && t6.contains("Which do you prefer?") && c.askBoxFragmentCount() == boxes,
               "askBoxFragments=\(c.askBoxFragmentCount()) of \(boxes)")

        // 7. The Answer sheet link (only the sheet's own links are counted: the message bar's Reply is on every reply; task native-reader-fx): on the Reply line of a turn with a sheet, its label by the ask state, and a click reaches the stub with the reader's sheet page.
        let hasLink1 = c.offset(ofLink: sheetLink(1), inTurn: u(1)) != nil, hasLink4 = c.offset(ofLink: sheetLink(4), inTurn: u(4)) != nil
        report("native reader asks box: the link reads Answer sheet on an open ask and Answered, open the answer sheet on a settled one, and a turn with no sheet has none",
               hasLink1 && hasLink4 && replyLine(1).hasSuffix("Answer sheet \u{2192}") && replyLine(4).hasSuffix("Answer sheet \u{2192}") && replyLine(2).hasSuffix("Answered \u{00B7} open the answer sheet") && c.offset(ofLink: sheetLink(2), inTurn: u(2)) != nil
                 && c.linkCount(prefix: "conn-reader:turn?a=sheet", inTurn: u(0)) == 0 && c.linkCount(prefix: "conn-reader:turn?a=sheet", inTurn: u(5)) == 0,
               "reply1=\(replyLine(1)) reply2=\(replyLine(2))")
        // A click opens the native answer sheet (slice D4) for that reply: this made-up conversation has no `a/` object, so the sheet says so; the sheet's own check
        // (`native-reader-sheet`) reads real cards. A Watch column's model has a sheet of its own.
        let clicked = click(sheetLink(1), turn: 1)
        _ = await NativeReaderCheck.until(wait, 5) { reader.answerSheet.phase != .loading }
        report("native reader asks box: a click on the link opens the native answer sheet for that reply (no browser, no request outside the reader's files)",
               clicked && reader.answerSheet.isOpen && reader.answerSheet.openID == FakeReaderData.asksBoxSheet(1), "open=\(reader.answerSheet.isOpen) id=\(reader.answerSheet.openID ?? "none") phase=\(reader.answerSheet.phase)")
        reader.answerSheet.close()
        if let make = model.watch.makeNativeModel {
            let pane = make()
            report("native reader asks box: a Watch column's model has an answer sheet of its own, so its link opens too", pane.answerSheet !== reader.answerSheet && pane.answerSheet.host === pane, "same=\(pane.answerSheet === reader.answerSheet)")
        } else {
            report("native reader asks box: a Watch column's model has an answer sheet of its own", false, "the app has no native column model")
        }

        // 8. A live update settles turn 1's ask while it is folded: the box goes, the link's words change, the tag changes; the old state comes back the same way.
        func conversation(settling: Bool) -> LiveConversation? {
            var ex = FakeReaderData.asksBoxExchanges(id: session)
            if settling { ex[1]["ask_state"] = "settled"; ex[1]["settled_by"] = "chat" }
            guard let data = try? JSONSerialization.data(withJSONObject: ["id": session, "exchanges": ex] as [String: Any]) else { return nil }
            return try? LiveConversation.decode(data)
        }
        if let settled = conversation(settling: true), let original = conversation(settling: false) {
            await reader.apply(settled)
            // The rebuilt turn is put in the text a moment after the apply returns (it is built off the main thread): wait for it, as a loaded machine needs more than a fixed pause.
            _ = await NativeReaderCheck.until(wait, 10) { replyLine(1).hasSuffix("Answered \u{00B7} open the answer sheet") }
            c.settle(); await wait(0.4)
            report("native reader asks box: a live update that settles a folded ask takes its box away and changes the link and the tag",
                   c.askBoxFragmentCount() == boxes - 1 && replyLine(1).hasSuffix("Answered \u{00B7} open the answer sheet") && c.turnText(u(1)).prefix(400).contains("Answered"),   // the tag is on the card's header line (slice Q3)
                   "askBoxFragments=\(c.askBoxFragmentCount()) reply1=\(replyLine(1))")
            c.scrollToTurn(uid: u(1)); c.settle(); await wait(0.3)
            await shot(model, "native-reader-asksbox-settled-light.png")
            await reader.apply(original)
            _ = await NativeReaderCheck.until(wait, 10) { replyLine(1).hasSuffix("Answer sheet \u{2192}") }
            c.settle(); await wait(0.3)
            report("native reader asks box: the live update that opens the ask again brings the box back", c.askBoxFragmentCount() == boxes && replyLine(1).hasSuffix("Answer sheet \u{2192}"), "askBoxFragments=\(c.askBoxFragmentCount())")
        } else {
            report("native reader asks box: a live update that settles a folded ask takes its box away", false, "the made-up conversation did not decode")
        }

        // 9. The same pictures in the dark appearance.
        model.appearance = .dark; await wait(0.6)
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-asksbox-folded-dark.png")
        c.scrollToTurn(uid: u(1)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-asksbox-typed-dark.png")
        c.scrollToTurn(uid: u(2)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-asksbox-settled-dark.png")
        model.appearance = saved.appearance; await wait(0.3)
    }
}
