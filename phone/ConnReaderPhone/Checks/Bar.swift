// The phone check's message bar steps (slice D1): the same behaviour as Conn's `native-reader-bar` check on made-up conversations, with a recording
// stand-in as the sender (no pane, no reader, no network). On the iPhone Enter is a new line and the Send button sends; the steps drive the model
// the button calls, since a SwiftUI button cannot be pressed through an accessibility lookup in a headless launch.
import SwiftUI
import UIKit

extension PhoneCheck {
    func barSteps() async {
        let r = store.reader, c = r.controller
        let saved = (bar: r.bar, source: r.source)
        defer { r.bar = saved.bar; r.source = saved.source }
        let dir = store.folder.deletingLastPathComponent().appendingPathComponent("bar-live")
        try? FakeReaderData.write(FakeReaderData.barConversations(), to: dir)
        r.source = FolderReaderSource(folder: dir)
        let sent = FixtureSender()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        bar.holdSeconds = 0.3
        r.bar = bar
        let a = FakeReaderData.barSessions[0], b = FakeReaderData.barSessions[1]
        func uid(_ n: Int) -> String { FakeReaderData.uid(a, n) }
        r.show(session: a)
        await until(15) { r.phase == .ready && r.whole && r.session == a && bar.conversation == a }
        c.settle(); await wait(0.5)
        report("the bar is under the conversation, named for its agent, with Send off for nothing typed", r.phase == .ready && bar.name == "Cart agent" && !bar.canSend && bar.boxEnabled, "name=\(bar.name)")
        shot("phone-bar-idle")

        func settled() async { await until(10) { !bar.flight && !bar.isHeld } }
        bar.text = "Looks good to me"
        bar.press()
        await wait(0.05)
        shot("phone-bar-held")
        bar.undo()
        await wait(0.6)
        var calls = await sent.calls
        report("Undo inside the window sends nothing and the words stay in the box", calls.isEmpty && bar.text == "Looks good to me", "calls=\(calls.count)")
        bar.press()
        await settled()
        calls = await sent.calls
        report("when the window ends the message goes once, exactly as typed, to the conversation's session", calls == [.init(session: a, text: "Looks good to me")] && bar.text.isEmpty, "calls=\(calls.map(\.text))")
        report("the status line says who it was sent to", bar.dockStatus()?.words.hasPrefix("Sent to fixture agent at ") == true, "status=\(bar.dockStatus()?.words ?? "none")")
        shot("phone-bar-sent")
        await until(5) { c.sentText.contains("Looks good to me") }
        report("the sent message shows faded at the end of the conversation until the log has it", c.sentText.contains("Looks good to me") && c.sentText.contains("fixture agent has it"), "end=\(c.sentText.count) chars")
        try? FakeReaderData.write(FakeReaderData.barConversations(arrived: "Looks good to me", at: Date().timeIntervalSince1970), to: dir)
        await r.pollOnce()
        await until(10) { r.turnCount == 4 && c.sentText.isEmpty }
        report("the faded copy goes when the conversation holds the message", r.turnCount == 4 && c.sentText.isEmpty, "turns=\(r.turnCount) end=\(c.sentText.count) chars")
        bar.dismissResult()

        let passage = "We ship the new totals on Friday"
        if let hit = c.search(passage).first { c.show(hit) }
        c.settle(); await wait(0.3)
        var clicked = false
        if let at = c.offset(ofLink: "conn-reader:turn?a=reply", inTurn: uid(0), index: 0) { clicked = c.activate(link: "conn-reader:turn?a=reply", atOffset: at) }
        let replyText = "## Plan for the cart\n\nWe ship the new totals on Friday, after the review.\n\n- Check the rounding\n- Check the refunds"
        let want = BarPointer.reply(at: FakeReaderData.barStart + 60, reply: replyText, passage: passage)
        report("Reply on a reply puts the page's exact pointer, with the selected passage, on the chip", clicked && bar.target?.pointer == want, "clicked=\(clicked) pointer=\(bar.target?.pointer ?? "none")")
        await wait(0.3); shot("phone-bar-pointer")
        bar.text = "Yes, go ahead."
        bar.press()
        await settled()
        calls = await sent.calls
        report("the message sent after a Reply is the pointer then the words", calls.last?.text == want + "Yes, go ahead." && bar.target == nil, "last=\(calls.last?.text ?? "none")")
        bar.dismissResult()

        // The run of steps is a folded row: open it, then click its first step.
        r.toggle("run:0", atTurn: 1); c.settle(); await wait(0.3)
        var stepClick = false
        if let at = c.offset(ofLink: "conn-reader:step?i=0", inTurn: uid(1), index: 0) { stepClick = c.activate(link: "conn-reader:step?i=0", atOffset: at) }
        await until(5) { r.sheet != nil }
        r.askAboutStep()
        let stepWant = BarPointer.step(at: FakeReaderData.barStart + 605, kind: "Ran", summary: "swift test --filter CartTests")
        report("\"Ask about this\" on a step closes the sheet and points the bar at the step", stepClick && r.sheet == nil && bar.target?.pointer == stepWant, "clicked=\(stepClick) pointer=\(bar.target?.pointer ?? "none")")
        bar.dropPointer()

        struct Blocked: SendGate {
            func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
        }
        bar.gate = Blocked()
        bar.text = "Are you there?"
        let why = bar.disabledReason ?? ""
        bar.press()
        await wait(0.3); shot("phone-bar-refused")
        report("a blocked agent disables Send with the page's words and nothing is held", !bar.canSend && !bar.isHeld && why.contains("permission prompt"), "reason=\(why)")
        bar.gate = OpenSendGate(); bar.text = ""

        let n0 = await sent.calls.count
        bar.text = "/clear"
        bar.press()
        let asked = bar.commandOpen == "/clear" && !bar.isHeld
        bar.press()
        let held = bar.isHeld
        await settled()
        calls = await sent.calls
        report("/clear asks first, a second press sends it, and it goes alone", asked && held && calls.count == n0 + 1 && calls.last?.text == "/clear", "asked=\(asked) held=\(held) last=\(calls.last?.text ?? "none")")
        bar.dismissResult()

        let n1 = await sent.calls.count
        bar.text = String(repeating: "a", count: 4001)
        bar.press()
        let over = !bar.isHeld && bar.resultText == "The message is over 4000 characters."
        bar.dismissResult()
        bar.text = String(repeating: "a", count: 4000)
        bar.press()
        await settled()
        let n2 = await sent.calls.count
        report("4000 characters are sent and 4001 are refused", over && n2 == n1 + 1, "over=\(over) sent=\(n2 - n1)")
        bar.dismissResult()

        bar.text = "Words I have not sent"
        r.show(session: b)
        await until(15) { r.phase == .ready && r.session == b && bar.conversation == b }
        let empty = bar.text.isEmpty
        r.show(session: a)
        await until(15) { r.phase == .ready && r.session == a && bar.conversation == a }
        report("the draft is kept for a conversation across a switch away and back", empty && bar.text == "Words I have not sent", "emptyInOther=\(empty) back=\(bar.text)")
        c.settle(); await wait(0.3)

        bar.point(DraftTarget(title: "Reply to Cart agent \u{00B7} 14:02", pointer: "Re your reply at 14:02 (\"Plan\"): ", passage: passage))
        bar.text = (1...9).map { "Line \($0) of a longer message that wraps." }.joined(separator: "\n")
        await wait(0.4); shot("phone-bar-long")
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        window?.overrideUserInterfaceStyle = .dark
        await wait(0.6); shot("phone-bar-long-dark")
        window?.overrideUserInterfaceStyle = .unspecified
        bar.sender = nil
        await wait(0.3)
        report("with writes off the box stays editable with its text kept, Send is dim and the bar says so in one line", bar.boxEnabled && !bar.canSend && bar.disabledReason == WritesWords.barOff && bar.text.hasPrefix("Line 1 of"), "reason=\(bar.disabledReason ?? "none")")
        bar.sender = sent
        bar.text = ""; bar.dropPointer()
    }
}
