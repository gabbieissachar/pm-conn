// Multi-machine X1 and X2 on the phone: another machine's conversation opens, the picker and the header say which machine it is on and how that
// machine is, its turns have their own buttons, its answer sheet opens and its star is kept on that machine. The phone has no window title bar, so the
// machine lines are under the reader's header. The star and the bar go to the stand-ins this app holds: they talk to no reader and no other machine.
import SwiftUI
import UIKit

extension PhoneCheck {
    func machinesSteps() async {
        let r = store.reader, c = r.controller
        typealias FX = FakeReaderData
        r.show(session: FX.farSession)
        await until(15) { r.phase == .ready && r.whole && r.session == FX.farSession }
        c.scrollToBottom(); c.settle(); await wait(0.6)
        report("another machine's conversation opens, and the header has the machine lines and names its machine",
               r.phase == .ready && r.turnCount == 3 && r.farMachine == FX.farUpMachine && r.machines.count == 4 && r.showsMachineLines, "turns=\(r.turnCount) far=\(r.farMachine ?? "none") machines=\(r.machines.count)")
        let rows = r.pickerSections.flatMap(\.rows)
        let upRow = rows.first { $0.id == FX.farSession }?.text ?? "", downRow = rows.first { $0.id == FX.farDownSession }?.text ?? ""
        report("the picker leads a far row with its machine and says what it last reported",
               upRow.hasPrefix("lab-1 \u{00B7} Working \u{00B7} far-review") && downRow.hasPrefix("lab-2 \u{00B7} unknown since "), "up=\(upRow) down=\(downRow)")
        var files: [String] = [], buttons: Set<String> = []
        c.storage.enumerateAttribute(.link, in: NSRange(location: 0, length: c.storage.length)) { v, _, _ in
            guard let url = (v as? URL) ?? (v as? String).flatMap(URL.init(string:)), let action = ReaderAction(url) else { return }
            if case .file(let path) = action { files.append(path) }
            if case .turn(let name, _) = action, ["pin", "hide", "queue", "reply", "sheet"].contains(name) { buttons.insert(name) }
        }
        let chips = c.linkCount(prefix: "conn-reader:turn?a=doc", inTurn: FX.uid(FX.farSession, 0))
        report("a far turn has Pin, Hide, Queue and Reply, its answer sheet button, its file chips, and no path is a link on this device",
               buttons == ["pin", "hide", "queue", "reply", "sheet"] && files.isEmpty && chips > 0, "buttons=\(buttons.sorted()) files=\(files) chips=\(chips)")
        shot("phone-machines-far")
        r.openNewestAnswerSheet()
        await r.answerSheet.opened()
        r.answerSheet.pick("A1", "yes")
        report("another machine's answer sheet opens, and says which machine its answers go to",
               r.answerSheet.current?.machine == FX.farUpMachine && r.answerSheet.canSend && r.answerSheet.why?.text == "Send goes straight to far-review in Herdr on lab-1.",
               "machine=\(r.answerSheet.current?.machine ?? "none") why=\(r.answerSheet.why?.text ?? "none")")
        await wait(0.4)
        shot("phone-machines-sheet")
        r.answerSheet.clear()
        r.answerSheet.close()
        await wait(0.3)
        let writer = r.writer as? FixtureReaderWriter
        await r.toggleStar()
        let star = await writer?.calls.last?.json
        report("the message bar sends to that machine, and the star is kept there",
               r.bar?.disabledReason == nil && r.bar?.toLine == "To far-review on lab-1 \u{00B7} working" && r.isStarred && star?["op"] as? String == "star" && star?["machine"] as? String == FX.farUpMachine,
               "to=\(r.bar?.toLine ?? "none") reason=\(r.bar?.disabledReason ?? "none") starred=\(r.isStarred)")
        await r.toggleStar()
        r.show(session: FX.farDownSession)
        await until(15) { r.phase == .ready && r.whole && r.session == FX.farDownSession }
        c.scrollToBottom(); c.settle(); await wait(0.6)
        report("a machine that does not answer is said since when", r.bar?.disabledReason?.hasPrefix("lab-2 is not reachable since ") == true, "reason=\(r.bar?.disabledReason ?? "none")")
        shot("phone-machines-down")
        r.show(session: FX.fixtureSessions[0])
        await until(15) { r.phase == .ready && r.whole && r.session == FX.fixtureSessions[0] }
        await wait(0.3)
        report("back on this device's conversations the bar is as it was", r.farMachine == nil && r.bar?.boxEnabled == true && r.canStar, "far=\(r.farMachine ?? "no") box=\(r.bar?.boxEnabled ?? false)")
    }
}
