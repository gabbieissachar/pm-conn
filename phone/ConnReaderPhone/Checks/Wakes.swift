// The phone check's steps for slice Q6 (wake-up rows and dividers): the same rows, runs and dividers as on the Mac, drawn by the same layout fragment, on the "Wake-ups" made-up
// leader conversation (`FakeReaderData+Wakes.swift`). What only a simulator run can show is the row fragment on UIKit's text view: that a row is one line cut with an ellipsis at a
// phone's width, that a press on a run opens it, and that the picture has the dashed lines and the hairlines.
import Foundation
import SwiftUI
import UIKit

extension PhoneCheck {
    func wakesSteps() async {
        let r = store.reader, c = r.controller
        let id = FakeReaderData.wakesSession
        func wu(_ n: Int) -> String { FakeReaderData.uid(id, n) }
        r.show(session: id)
        await until(15) { r.phase == .ready && r.whole && r.session == id && r.turnCount == FakeReaderData.wakesTurns }
        c.settle(); await wait(0.5)
        c.scrollToTurn(uid: wu(0)); c.settle(); await wait(0.4); c.settle()

        report("the phone has one slot for each turn of the leader conversation and each closed run is the row in its first turn's slot",
               c.uids.count == FakeReaderData.wakesTurns && FakeReaderData.wakesRuns.allSatisfy { run in c.turnText(wu(run.first)).contains("\(run.count) wake-ups, nothing new") && ((run.first + 1)..<(run.first + run.count)).allSatisfy { c.turnText(wu($0)).isEmpty } },
               "slots=\(c.uids.count)")
        report("the count line says how many wake-ups are folded", r.countLine.contains("\(FakeReaderData.wakesFolded) wake-ups folded"), "line=\(r.countLine)")
        let rows = c.rowInfos
        report("the phone draws the first run in view as a row on one line", rows.first { $0.kind == 1 }?.words.contains("12 wake-ups, nothing new") == true && rows.allSatisfy { $0.lines == 1 }, "rows=\(rows.map { "\($0.kind):\($0.lines)" })")
        shot("phone-wakes")
        // The line of the wake-up that added something, and the dividers, further down.
        c.scrollToTurn(uid: wu(15)); c.settle(); await wait(0.4); c.settle()
        let down = c.rowInfos
        report("the phone draws a wake-up that added something as one line, cut with an ellipsis, and the doorbell and the change of session as divider lines",
               down.filter { $0.kind == 2 }.count == 1 && down.filter { $0.kind == 2 }.allSatisfy { $0.lines == 1 } && down.filter { $0.kind == 3 }.count >= 1, "rows=\(down.map { "\($0.kind):\($0.lines)" })")
        shot("phone-wakes-lines")
        c.scrollToTurn(uid: wu(0)); c.settle(); await wait(0.3); c.settle()

        // A press on a run opens it in place (the link a tap on its text follows).
        let before = c.length
        c.activate(link: "conn-reader:turn?a=wake&v=run", atOffset: c.turnStart(wu(2)) ?? 0)
        c.settle(); await wait(0.3); c.settle()
        report("a tap on a run opens its rows in place on the phone", !c.storage.string.contains("12 wake-ups, nothing new") && c.storage.string.contains("heartbeat 12") && c.length > before && c.uids.count == FakeReaderData.wakesTurns,
               "length \(before) to \(c.length)")
        shot("phone-wakes-opened")

        // Every wake-up in full, and folded again.
        r.toggleWakes()
        await until(15) { !c.storage.string.contains("7 wake-ups, nothing new") }
        report("showing every wake-up draws each as its line and no run", r.showWakes && !c.storage.string.contains("wake-ups, nothing new") && c.rowInfos.contains { $0.kind == 2 }, "showWakes=\(r.showWakes)")
        r.toggleWakes()
        await until(15) { c.storage.string.contains("7 wake-ups, nothing new") }
        report("folding them again brings the rows back and keeps the run that was opened open", !r.showWakes && c.storage.string.contains("7 wake-ups, nothing new") && c.storage.string.contains("heartbeat 11"), "")

        // A jump to a turn inside a closed run opens it.
        r.go(to: wu(26)); c.settle(); await wait(0.3); c.settle()
        report("a jump to a turn inside a closed run opens the run on the phone", c.storage.string.contains("heartbeat 16") && !c.storage.string.contains("3 wake-ups, nothing new"), "")
    }
}
