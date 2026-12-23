// `--ui-check` steps for the native reader's message bar (slice D1, README "The native reader"):
//   CONN_UI_CHECK_ONLY=native-reader-bar CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_SHOT_DIR=<folder>     pictures of the bar, light and dark
// Everything runs in this process on made-up conversations in a temporary folder. Every send goes to a recording stand-in (`FixtureSender`): no
// pane, no reader route and no network is ever reached, and a step asserts that the launch's own sender is not the HTTP one.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderBarCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    struct Blocked: SendGate {
        func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the message bar (made-up conversations only; run with --fixture)"); return }
        let reader = model.nativeReader
        let c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, bar: reader.bar, source: reader.source)
        defer { reader.bar = saved.bar; reader.source = saved.source }
        let until = NativeReaderCheck.until

        // 1. The launch's own bar: a fixture launch sends to the stand-in, never to the reader's route.
        report("message bar: a fixture launch has a bar whose sender is the recording stand-in, not the reader's route",
               saved.bar?.sender is FixtureSender && !(saved.bar?.sender is HTTPReaderSender), "sender=\(saved.bar?.sender.map { "\(type(of: $0))" } ?? "none")")

        // 2. Made-up conversations, a bar of this check's own (short window, memory drafts, a sender that records).
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true; model.webTab = .reader
        // Showing the Reader tab makes the app pin the reader to the selected agent a moment later: let that pass before this check's own conversation is shown.
        await wait(1.0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-bar-\(UUID().uuidString)")
        try? FakeReaderData.write(FakeReaderData.barConversations(), to: dir.appendingPathComponent("live"))
        reader.source = FolderReaderSource(folder: dir.appendingPathComponent("live"))
        let sent = FixtureSender()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        bar.holdSeconds = 0.3
        reader.bar = bar
        let a = FakeReaderData.barSessions[0], b = FakeReaderData.barSessions[1]
        func uid(_ n: Int) -> String { FakeReaderData.uid(a, n) }
        reader.show(session: a)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == a }
        c.settle(); await wait(0.5)
        report("message bar: the bar is under the conversation, named for its agent, and Send is off with nothing typed",
               reader.phase == .ready && bar.conversation == a && bar.name == "Cart agent" && !bar.canSend && bar.boxEnabled, "phase=\(reader.phase) name=\(bar.name) canSend=\(bar.canSend)")
        await shot(model, "native-reader-bar-idle-light.png")

        func settled() async { _ = await until(wait, 10) { !bar.flight && !bar.isHeld } }

        // 3. Undo inside the window sends nothing; the same words then go once when the window ends.
        bar.text = "Looks good to me"
        bar.press()
        await wait(0.05)
        let heldLine = bar.dockStatus()?.words ?? ""
        await shot(model, "native-reader-bar-held-light.png")
        bar.undo()
        await wait(0.6)
        var calls = await sent.calls
        report("message bar: Undo inside the window sends nothing and the words stay in the box", calls.isEmpty && bar.text == "Looks good to me" && heldLine.hasPrefix("Sending in "),
               "calls=\(calls.count) held=\(heldLine) text=\(bar.text.count) chars")
        bar.press()
        await settled()
        calls = await sent.calls
        report("message bar: when the window ends the message goes once, exactly as typed, to the conversation's session, and the box empties",
               calls == [.init(session: a, text: "Looks good to me", images: [])] && bar.text.isEmpty, "calls=\(calls.map(\.text)) box=\(bar.text.count) chars")
        report("message bar: the status line says who it was sent to", bar.dockStatus()?.words.hasPrefix("Sent to fixture agent at ") == true, "status=\(bar.dockStatus()?.words ?? "none")")
        await shot(model, "native-reader-bar-sent-light.png")
        _ = await until(wait, 5) { reader.controller.sentText.contains("Looks good to me") }
        report("message bar: the sent message shows faded at the end of the conversation until the log has it", reader.controller.sentText.contains("Looks good to me") && reader.controller.sentText.contains("fixture agent has it"),
               "end=\(reader.controller.sentText.count) chars")
        try? FakeReaderData.write(FakeReaderData.barConversations(arrived: "Looks good to me", at: Date().timeIntervalSince1970), to: dir.appendingPathComponent("live"))
        await reader.pollOnce()
        _ = await until(wait, 10) { reader.turnCount == 4 && reader.controller.sentText.isEmpty }
        report("message bar: the faded copy goes when the conversation holds the message", reader.turnCount == 4 && reader.controller.sentText.isEmpty && reader.controller.turnText(uid(3)).contains("Looks good to me"),
               "turns=\(reader.turnCount) end=\(reader.controller.sentText.count) chars")
        bar.dismissResult()

        // 4. Reply: with a passage selected inside the turn, the chip carries the page's pointer and the sent text is pointer then words.
        let passage = "We ship the new totals on Friday"
        if let hit = c.search(passage).first { c.show(hit) }
        c.settle(); await wait(0.3)
        let before = bar.focusToken
        var clicked = false
        if let at = c.offset(ofLink: "conn-reader:turn?a=reply", inTurn: uid(0), index: 0) { clicked = c.activate(link: "conn-reader:turn?a=reply", atOffset: at) }
        let replyText = "## Plan for the cart\n\nWe ship the new totals on Friday, after the review.\n\n- Check the rounding\n- Check the refunds"
        let want = BarPointer.reply(at: FakeReaderData.barStart + 60, reply: replyText, passage: passage)
        report("message bar: Reply on a reply puts the page's exact pointer, with the selected passage, on the chip and focuses the box",
               clicked && bar.target?.pointer == want && bar.target?.passage == passage && bar.focusToken == before + 1,
               "clicked=\(clicked) pointer=\(bar.target?.pointer ?? "none")")
        await wait(0.3); await shot(model, "native-reader-bar-pointer-light.png")
        bar.text = "Yes, go ahead."
        bar.press()
        await settled()
        calls = await sent.calls
        report("message bar: the message sent after a Reply is the pointer then the words, and the chip is gone", calls.last?.text == want + "Yes, go ahead." && bar.target == nil, "last=\(calls.last?.text ?? "none")")
        bar.dismissResult()

        // 5. "Ask about this" on a step's sheet points the bar at the step.
        // The run of steps is a folded row: open it, then click its first step.
        reader.toggle("run:0", atTurn: 1); c.settle(); await wait(0.3)
        var stepClick = false
        if let at = c.offset(ofLink: "conn-reader:step?i=0", inTurn: uid(1), index: 0) { stepClick = c.activate(link: "conn-reader:step?i=0", atOffset: at) }
        _ = await until(wait, 5) { reader.sheet != nil }
        reader.askAboutStep()
        let stepWant = BarPointer.step(at: FakeReaderData.barStart + 605, kind: "Ran", summary: "swift test --filter CartTests")
        report("message bar: \"Ask about this\" on a step closes the sheet and points the bar at the step", stepClick && reader.sheet == nil && bar.target?.pointer == stepWant && bar.target?.title.hasPrefix("About a step \u{00B7} Cart agent \u{00B7} ") == true,
               "clicked=\(stepClick) sheetClosed=\(reader.sheet == nil) pointer=\(bar.target?.pointer ?? "none")")
        bar.dropPointer()

        // 6. A refusing gate turns Send off with the page's words, and nothing is held.
        bar.gate = Blocked()
        bar.text = "Are you there?"
        let blockedWhy = bar.disabledReason ?? ""
        bar.press()
        await wait(0.3); await shot(model, "native-reader-bar-refused-light.png")
        report("message bar: a blocked agent disables Send with the page's words and nothing is held", !bar.canSend && !bar.isHeld && blockedWhy.contains("permission prompt"), "reason=\(blockedWhy)")
        bar.gate = OpenSendGate()
        bar.text = ""

        // 7. /clear asks first, then goes alone.
        let n0 = await sent.calls.count
        bar.text = "/clear"
        bar.press()
        let asked = bar.commandOpen == "/clear" && !bar.isHeld
        bar.press()
        let held = bar.isHeld
        await settled()
        calls = await sent.calls
        report("message bar: /clear asks first, a second press sends it, and it goes alone", asked && held && calls.count == n0 + 1 && calls.last?.text == "/clear", "asked=\(asked) held=\(held) last=\(calls.last?.text ?? "none")")
        bar.dismissResult()

        // 8. The limit: 4000 characters go, 4001 are refused before anything is held.
        let n1 = await sent.calls.count
        bar.text = String(repeating: "a", count: 4001)
        bar.press()
        let over = !bar.isHeld && bar.resultText == "The message is over 4000 characters."
        bar.dismissResult()
        bar.text = String(repeating: "a", count: 4000)
        bar.press()
        await settled()
        let n2 = await sent.calls.count
        report("message bar: 4000 characters are sent and 4001 are refused", over && n2 == n1 + 1, "over=\(over) sent=\(n2 - n1)")
        bar.dismissResult()

        // 9. The draft survives a switch to another conversation and back.
        bar.text = "Words I have not sent"
        reader.show(session: b)
        _ = await until(wait, 15) { reader.phase == .ready && reader.session == b && bar.conversation == b }
        let empty = bar.text.isEmpty
        reader.show(session: a)
        _ = await until(wait, 15) { reader.phase == .ready && reader.session == a && bar.conversation == a }
        report("message bar: the draft is kept for a conversation across a switch away and back", empty && bar.text == "Words I have not sent", "emptyInOther=\(empty) back=\(bar.text)")
        c.settle(); await wait(0.3)

        // 10. Long text and a pointer: the box grows, in both appearances.
        bar.point(DraftTarget(title: "Reply to Cart agent \u{00B7} 14:02", pointer: "Re your reply at 14:02 (\"Plan\"): ", passage: passage))
        bar.text = (1...9).map { "Line \($0) of a longer message that wraps." }.joined(separator: "\n")
        await wait(0.4); await shot(model, "native-reader-bar-long-light.png")
        model.appearance = .dark; await wait(0.6)
        await shot(model, "native-reader-bar-long-dark.png")
        bar.dropPointer(); bar.text = "Looks good to me"
        await wait(0.3); await shot(model, "native-reader-bar-idle-dark.png")
        bar.sender = nil
        await wait(0.3); await shot(model, "native-reader-bar-writes-off-dark.png")
        report("message bar: with writes off the box stays editable with the draft kept, Send is dim, and the bar says so in one line", bar.boxEnabled && bar.text == "Looks good to me" && !bar.canSend && bar.disabledReason == WritesWords.barOff, "reason=\(bar.disabledReason ?? "none") text=\(bar.text)")
        bar.sender = sent
        model.appearance = saved.appearance
        bar.text = ""; bar.dropPointer()
        try? FileManager.default.removeItem(at: dir)
        model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab
    }
}
