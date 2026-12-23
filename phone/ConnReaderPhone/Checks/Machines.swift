// Multi-machine X1 on the phone: another machine's conversation opens read only, the picker and the header say which machine it is on and how that
// machine is, and nothing in it acts. The phone has no window title bar, so the machine lines are under the reader's header. The star goes to the
// stand-in writer this app holds: it talks to no reader and no other machine.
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
        var acting: [String] = []
        c.storage.enumerateAttribute(.link, in: NSRange(location: 0, length: c.storage.length)) { v, _, _ in
            guard let url = (v as? URL) ?? (v as? String).flatMap(URL.init(string:)), let action = ReaderAction(url) else { return }
            if case .file = action { acting.append(url.absoluteString) }
            if case .turn(let name, _) = action, ["pin", "hide", "queue", "reply", "sheet"].contains(name) { acting.append(url.absoluteString) }
        }
        report("no button and no path link acts on this device", acting.isEmpty, "acting=\(acting)")
        shot("phone-machines-far")
        let writer = r.writer as? FixtureReaderWriter
        let before = (await writer?.calls.count) ?? 0
        await r.toggleStar()
        let after = (await writer?.calls.count) ?? 0
        report("the message bar is one line that says why, and the star posts nothing",
               r.bar?.disabledReason == "Read only: this conversation is on lab-1. Send from the web reader page." && r.bar?.canSend == false && !r.canStar && after == before,
               "reason=\(r.bar?.disabledReason ?? "none") calls=\(after - before)")
        r.show(session: FX.farDownSession)
        await until(15) { r.phase == .ready && r.whole && r.session == FX.farDownSession }
        c.scrollToBottom(); c.settle(); await wait(0.6)
        report("a machine that does not answer is said since when", r.bar?.disabledReason?.hasPrefix("Read only: lab-2 is not reachable since ") == true, "reason=\(r.bar?.disabledReason ?? "none")")
        shot("phone-machines-down")
        r.show(session: FX.fixtureSessions[0])
        await until(15) { r.phase == .ready && r.whole && r.session == FX.fixtureSessions[0] }
        await wait(0.3)
        report("back on this device's conversations the bar is as it was", r.farMachine == nil && r.bar?.boxEnabled == true && r.canStar, "far=\(r.farMachine ?? "no") box=\(r.bar?.boxEnabled ?? false)")
    }
}
