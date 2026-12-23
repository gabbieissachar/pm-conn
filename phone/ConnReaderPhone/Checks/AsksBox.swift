// The phone check's steps for slice C4 (the asks box): the same made-up "Asks box" conversation as Conn's `native-reader-c4` check, read where the platform
// allows. The phone draws the "Answer sheet" link too (slice D4's native sheet opens there; its own steps are in `Sheet.swift`).
import SwiftUI
import UIKit

extension PhoneCheck {
    func asksBoxSteps() async {
        let r = store.reader, c = r.controller
        let session = FakeReaderData.asksBoxSession
        let questions = FakeReaderData.asksBoxQuestions
        func u(_ n: Int) -> String { FakeReaderData.uid(session, n) }
        func click(_ link: String, turn n: Int) -> Bool {
            guard let at = c.offset(ofLink: link, inTurn: u(n)) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        func occurrences(_ needle: String, in s: String) -> Int { s.components(separatedBy: needle).count - 1 }
        r.show(session: session)
        await until(15) { r.phase == .ready && r.whole && r.session == session && r.turnCount == 7 }
        c.settle(); await wait(0.5)

        let t0 = c.turnText(u(0))
        let at = questions.map { t0.range(of: $0)?.lowerBound }
        let bodyAt = t0.range(of: "found1 ")?.lowerBound
        let inOrder = at.allSatisfy { $0 != nil } && at[0]! < at[1]! && at[1]! < at[2]! && bodyAt != nil && at[2]! < bodyAt!
        let boxes = c.askBoxFragmentCount()
        report("a long reply that asks is folded with its three questions in a box above it, drawn by the box fragment",
               t0.contains("Show full reply (") && !t0.contains("after1 ") && inOrder && boxes == 3 && c.boxFragmentCount() == 0, "folded=\(t0.contains("Show full reply (")) inOrder=\(inOrder) askBoxFragments=\(boxes) codeBoxFragments=\(c.boxFragmentCount())")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.5); c.settle()
        shot("phone-asksbox-folded")

        let folded = c.length
        let opened = click("conn-reader:toggle?k=reply", turn: 0)
        c.settle(); await wait(0.4)
        let open0 = c.turnText(u(0))
        report("opening the reply takes the box away, and folding it gives the folded text back", opened && open0.contains("after80") && questions.allSatisfy { occurrences($0, in: open0) == 1 } && c.askBoxFragmentCount() == boxes - 1, "askBoxFragments=\(c.askBoxFragmentCount())")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        shot("phone-asksbox-open")
        _ = click("conn-reader:toggle?k=reply", turn: 0)
        c.settle()
        report("folding again gives the folded text back with its box", c.length == folded && c.askBoxFragmentCount() == boxes, "length \(folded) to \(c.length) askBoxFragments=\(c.askBoxFragmentCount())")

        let t1 = c.turnText(u(1))
        report("a typed ask lists four cards and counts the rest, and keeps its box when opened",
               t1.contains("E1 Which option 1 do you want for the cart? - recommended: take option 1") && !t1.contains("E5") && t1.contains("and 5 more in the answer sheet"), "chars=\(t1.count)")
        _ = click("conn-reader:toggle?k=reply", turn: 1)
        c.settle(); await wait(0.3)
        report("the typed ask keeps its box above the opened reply", c.turnText(u(1)).contains("typed120") && c.askBoxFragmentCount() == boxes, "askBoxFragments=\(c.askBoxFragmentCount())")
        _ = click("conn-reader:toggle?k=reply", turn: 1)
        c.scrollToTurn(uid: u(1)); c.settle(); await wait(0.5); c.settle()
        shot("phone-asksbox-typed")

        // The phone draws the Answer sheet link on the replies that have a sheet (turns 1, 2 and 4), as the Mac does.
        let sheetLinks = (0..<7).map { c.linkCount(prefix: "conn-reader:turn?a=sheet", inTurn: u($0)) }
        report("the phone draws the Answer sheet link on the replies that have a sheet", sheetLinks == [0, 1, 1, 0, 1, 0, 0] && TurnTextMaker.plain(c.turnText(u(1))).contains("Answer sheet \u{2192}") && TurnTextMaker.plain(c.turnText(u(2))).contains("open the answer sheet"), "sheetLinks=\(sheetLinks)")
        c.scrollToTurn(uid: u(2)); c.settle(); await wait(0.4)
        shot("phone-asksbox-settled")
    }
}
