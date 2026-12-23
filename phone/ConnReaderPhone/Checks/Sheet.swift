// The phone check's answer sheet steps (slice D4): the same behaviour as Conn's `native-reader-sheet` check on the same made-up "Answer sheet" conversation, with a
// recording stand-in as the sender (no pane, no reader, no network). The sheet fills the reader's column on the iPhone; the steps drive the model that each button calls,
// since a SwiftUI button cannot be pressed through an accessibility lookup in a headless launch, and take pictures in both appearances.
import SwiftUI
import UIKit

extension PhoneCheck {
    func sheetSteps() async {
        let r = store.reader, c = r.controller, sheet = r.answerSheet
        let session = FakeReaderData.sheetSession
        let saved = r.bar
        defer { sheet.close(); r.bar = saved }
        let sent = FixtureSender()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        r.bar = bar
        func u(_ n: Int) -> String { FakeReaderData.sheetTurnID(n) }
        func link(_ n: Int) -> String { "conn-reader:turn?a=sheet&v=\(FakeReaderData.sheetID(n))" }
        func opened(_ n: Int) async -> Bool {
            sheet.close()
            var ok = false
            if let at = c.offset(ofLink: link(n), inTurn: u(n)) { ok = c.activate(link: link(n), atOffset: at) }
            await until(10) { sheet.phase == .ready }
            await wait(0.4)
            return ok && sheet.phase == .ready && sheet.openID == FakeReaderData.sheetID(n)
        }

        r.show(session: session)
        await until(15) { r.phase == .ready && r.whole && r.session == session && r.turnCount == 5 }
        c.settle(); await wait(0.5)
        let replyLine = TurnTextMaker.plain(c.turnText(u(0))).components(separatedBy: "\n").first { $0.hasPrefix("Answer") } ?? ""
        report("the Answer sheet conversation opens and its replies carry the Answer sheet link, which the phone now draws", r.turnCount == 5 && replyLine.hasSuffix("Answer sheet \u{2192}") && c.offset(ofLink: link(0), inTurn: u(0)) != nil, "turns=\(r.turnCount) reply0=\(replyLine)")

        let first = await opened(0)
        report("a click on the link opens the native sheet with its cards in the reply's order", first && sheet.current?.cards.map(\.key) == (1...7).map { "R\($0)" } && sheet.sheets.count == 5, "keys=\(sheet.current?.cards.map(\.key) ?? [])")
        shot("phone-sheet-open")

        sheet.fill()
        sheet.pick("R3", "ten")
        sheet.openOwn("R5"); sheet.setOwn("R5", "first;\nsecond  third")
        let pointer = BarPointer.reply(at: FakeReaderData.sheetReplyAt(0), reply: FakeReaderData.sheetReply(0))
        let line = "R1=now;R2=lead;R3=ten;R4=both;R5=first, second third;R6=yes;R7=staged"
        report("Fill recommended and a custom answer make the page's exact line: the pointer, then the answers in card order, the semicolon and line break turned into a comma", sheet.message == pointer + line, "message=\(sheet.message)")
        await wait(0.3); shot("phone-sheet-picked")

        sheet.copy()
        report("Copy puts the exact line on the pasteboard", UIPasteboard.general.string == pointer + line && sheet.copied == true, "copied=\(String(describing: sheet.copied))")

        sheet.send(); sheet.send()
        await until(10) { !sheet.isSending }
        var calls = await sent.calls
        report("Send puts the exact line on the stand-in once, to the sheet's session, even with two presses", calls == [.init(session: session, text: pointer + line, images: [])] && sheet.sendLabel == "Sent" && !sheet.canSend, "calls=\(calls.count) label=\(sheet.sendLabel)")
        sheet.send()
        await wait(0.2)
        calls = await sent.calls
        report("the same line again sends nothing", calls.count == 1, "calls=\(calls.count)")
        await wait(0.2); shot("phone-sheet-sent")

        struct Blocked: SendGate {
            func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
        }
        sheet.pick("R3", "all")
        bar.gate = Blocked()
        let why = sheet.sendReason ?? ""
        sheet.send()
        await wait(0.2); shot("phone-sheet-blocked")
        let n = await sent.calls.count
        report("a blocked agent turns Send off in the page's words and sends nothing", why.contains("permission prompt") && !sheet.canSend && n == 1, "reason=\(why) calls=\(n)")
        bar.gate = OpenSendGate()
        bar.sender = nil
        report("with writes off the sheet cannot send", sheet.sendReason?.hasPrefix("Writes are off") == true && !sheet.canSend, "reason=\(sheet.sendReason ?? "none")")
        bar.sender = sent
        sheet.clear()

        let part = await opened(1)
        sheet.fill()
        report("a part-answered sheet locks the answered cards and leaves them out of the line", part && sheet.banner?.text.hasPrefix("Part answered") == true && sheet.answers == "S3=rename;S4=move", "answers=\(sheet.answers)")
        c.settle(); await wait(0.3); shot("phone-sheet-part")
        let answered = await opened(2)
        report("an answered sheet is finished, with its sent correction read only", answered && sheet.isFinished && !sheet.canSend && sheet.corrections.map(\.key) == ["N2"], "finished=\(sheet.isFinished)")
        shot("phone-sheet-answered")
        let typed = await opened(3)
        report("a typed ask shows its record and gates", typed && sheet.current?.typed?.sha == "5a7c91e0" && sheet.current?.cards[0].gate?.state == "open", "typed=\(sheet.current?.typed?.sha ?? "none")")
        shot("phone-sheet-typed")
        let groups = await opened(4)
        report("a reply in two review groups shows both groups", groups && sheet.current?.groups.count == 2, "groups=\(sheet.current?.groups.count ?? 0)")
        shot("phone-sheet-groups")

        _ = await opened(0)
        sheet.replyOpen = true
        await wait(0.5); shot("phone-sheet-reply")
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        window?.overrideUserInterfaceStyle = .dark
        await wait(0.6); shot("phone-sheet-reply-dark")
        sheet.replyOpen = false
        await wait(0.3); shot("phone-sheet-open-dark")
        _ = await opened(1); shot("phone-sheet-part-dark")
        window?.overrideUserInterfaceStyle = .unspecified
        sheet.close()
        report("Close takes the sheet away", !sheet.isOpen, "open=\(sheet.isOpen)")
    }
}
