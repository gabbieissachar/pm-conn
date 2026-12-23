// The phone check's marks steps (slice C3): the same entry points as Conn's `native-reader-marks` check, on the made-up marks conversation and the
// in-memory stand-in for the reader's stores (the phone app never reaches a reader). A click is made through `activate(link:atOffset:)`; the panels
// open through the model, as a header button does, and are photographed in the app's window.
import Foundation
import SwiftUI
import UIKit

extension PhoneCheck {
    func marksSteps() async {
        let r = store.reader, c = r.controller, marks = r.marks
        let session = FakeReaderData.marksSession
        func uid(_ n: Int) -> String { FakeReaderData.uid(session, n) }
        func text(_ n: Int) -> String { TurnTextMaker.plain(c.turnText(uid(n))) }
        func replyLine(_ n: Int) -> String { text(n).components(separatedBy: "\n").first { $0.hasSuffix(" Reply") } ?? "" }
        func click(_ link: String, turn n: Int) -> Bool {
            guard let at = c.offset(ofLink: link, inTurn: uid(n)) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        let seeded = marks.backend
        marks.noticeSeconds = 60
        r.show(session: session)
        await until(15) { r.phase == .ready && r.whole && r.session == session && marks.loaded }
        c.settle(); await wait(0.5)
        report("the marks conversation opens with its marks drawn", r.turnCount == 12 && marks.pinsHere.count == 3 && marks.hiddenHere.count == 2 && marks.queueHere.count == 2 && replyLine(1).contains("Pinned") && replyLine(4).contains(" Done ") && !text(8).contains("Marks turn 8"),
               "pins=\(marks.pinsHere.count) hidden=\(marks.hiddenHere.count) queued=\(marks.queueHere.count) turns=\(r.turnCount) line1=\(replyLine(1)) line4=\(replyLine(4)) t8=\(text(8).prefix(60))")
        c.scrollToTurn(uid: uid(1)); c.settle(); await wait(0.4)
        shot("phone-marks-text")

        // The header's Hidden: a press shows the hidden parts where they are, and a second press leaves them out. It opens no panel.
        r.press(.hidden)
        c.settle(); await wait(0.3)
        let onShow = marks.showHidden && marks.panel == nil && text(8).contains("Marks turn 8") && replyLine(8).contains("Show again")
        r.press(.hidden)
        c.settle(); await wait(0.3)
        let leftOut = !marks.showHidden && !text(8).contains("Marks turn 8")
        report("the header's Hidden shows the hidden parts in place with Show again, and a second press leaves them out", onShow && leftOut, "onShow=\(onShow) leftOut=\(leftOut)")

        // Pin then unpin a reply: the label flips and the window's top line stays.
        // The text above the turn is laid out first (from the top), so its estimated height is the real one and the turn's top is what the pin must leave in place.
        c.scrollToTurn(uid: uid(0)); c.settle(); await wait(0.3)
        c.scrollToTurn(uid: uid(2)); c.settle(); await wait(0.4); c.settle()
        let top = c.turnTop(uid: uid(2)) ?? .nan, length = c.length
        let pinned = click("conn-reader:turn?a=pin&v=reply", turn: 2)
        await until(5) { marks.pinsHere.count == 4 }
        c.settle(); await wait(0.3); c.settle()
        let after = c.turnTop(uid: uid(2)) ?? .nan
        report("Pin on a reply becomes Pinned and the top line stays", pinned && marks.pinsHere.count == 4 && replyLine(2).contains("Pinned") && abs(after - top) < 1, "top \(Int(top)) to \(Int(after)) pt")
        _ = click("conn-reader:turn?a=pin&v=reply", turn: 2)
        await until(5) { marks.pinsHere.count == 3 }
        c.settle()
        report("Pinning again takes it off and gives the text back as it was", marks.pinsHere.count == 3 && c.length == length, "length \(length) to \(c.length)")

        // Hide a message and show it again.
        let words = "Marks message 11"
        _ = click("conn-reader:turn?a=hide&v=in", turn: 11)
        await until(5) { marks.hiddenHere.count == 3 }
        c.settle()
        let gone = !text(11).contains(words)
        marks.setShowHidden(true); c.settle(); await wait(0.3)
        let drawn = text(11).contains(words) && text(11).contains("Show again")
        shot("phone-marks-hidden-shown")
        // Show again is a button of the part while it is on show (the bubble of a hidden message is not drawn otherwise).
        _ = click("conn-reader:turn?a=hide&v=in", turn: 11)
        await until(5) { marks.hiddenHere.count == 2 }
        marks.setShowHidden(false); c.settle()
        report("Hide leaves a message out and the hidden on show draw it with Show again", gone && drawn && marks.hiddenHere.count == 2 && text(11).contains(words), "gone=\(gone) drawn=\(drawn)")

        // Queue a reply and mark it Done.
        _ = click("conn-reader:turn?a=queue&v=reply", turn: 2)
        await until(5) { marks.queueHere.count == 3 }
        let queued = replyLine(2).contains(" Done ")
        _ = click("conn-reader:turn?a=queue&v=reply", turn: 2)
        await until(5) { marks.queueHere.count == 2 }
        report("Queue sets a reply aside and Done takes it off", queued && marks.queueHere.count == 2 && marks.notice?.text == "Done \u{00B7} 2 left", "notice=\(marks.notice?.text ?? "none")")

        // The panels as sheets.
        for (name, panel) in [("pins", MarksModel.Panel.pins), ("queue", .queue)] {
            marks.togglePanel(panel)
            await wait(0.6)
            shot("phone-marks-\(name)")
        }
        marks.closePanel()

        // Writes off.
        marks.backend = nil
        let writer = r.writer
        r.writer = nil
        let offClick = click("conn-reader:turn?a=pin&v=reply", turn: 2)
        await until(5) { marks.notice?.text == MarksModel.writesOffText }
        report("with writes off a button says why and nothing changes", offClick && !marks.canWrite && marks.notice?.text == MarksModel.writesOffText && marks.pinsHere.count == 3, "clicked=\(offClick) notice=\(marks.notice?.text ?? "none")")
        shot("phone-marks-writes-off")
        marks.backend = seeded; r.writer = writer
        marks.dismissNotice()
    }
}
