// Slice C2's steps on the phone: the header's picker lists the conversations and a choice shows one, the count line numbers the turns, the three jumps land on
// the right turns and say when there is nowhere to go, and the star posts to the stand-in writer this app holds (it talks to no reader). The bare keys are Mac
// only (a touch screen has none), so they have no step.
import SwiftUI
import UIKit

extension PhoneCheck {
    func headerSteps() async {
        let r = store.reader, c = r.controller
        typealias FX = FakeReaderData
        let session = FX.navigationSession
        func u(_ n: Int) -> String { FX.uid(session, n) }
        func at(_ n: Int) -> Bool { abs((c.turnTop(uid: u(n)) ?? 999) - 8) < 6 }
        r.show(session: session)
        await until(15) { r.phase == .ready && r.whole && r.session == session && r.turnCount == FX.navigationTurns }
        c.settle(); await wait(0.5)

        report("the count line numbers the turns by who began them, the wake-ups and the asks that wait on you",
               r.countLine == "40 turns \u{00B7} 10 from you \u{00B7} 10 from Firstmate \u{00B7} 5 from other sessions \u{00B7} 15 wake-ups folded \u{00B7} 3 need you", "line=\(r.countLine)")
        let sections = r.pickerSections
        let rows = sections.flatMap(\.rows)
        report("the picker lists the conversations of the index and the one on screen is checked; the phone knows no agent, so no row has a state word",
               rows.contains { $0.id == session && $0.checked } && rows.count == r.conversations.count && r.conversations.allSatisfy { r.statusText($0) == nil },
               "rows=\(rows.count) conversations=\(r.conversations.count)")
        c.scrollToTurn(uid: u(8)); c.settle(); await wait(0.4)
        shot("phone-header-light")

        // The jumps, from the top: yours at 4 and 8, the asks at 9 and 21 (the folded one at 15 is skipped), and nothing after the last ask.
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.3)
        r.jump(.nextMine); c.settle(); await wait(0.3); c.settle()
        let n4 = at(4)
        r.jump(.nextMine); c.settle(); await wait(0.3); c.settle()
        let n8 = at(8)
        r.jump(.nextAsk); c.settle(); await wait(0.3); c.settle()
        let a9 = at(9)
        r.jump(.nextAsk); c.settle(); await wait(0.3); c.settle()
        let a21 = at(21)
        r.jump(.nextAsk)
        report("from the top, your next lands on 4 and 8 and the next ask on 9 and then 21; after the last ask the header says there is none",
               n4 && n8 && a9 && a21 && r.jumpNotice == "No later ask", "tops \(Int(c.turnTop(uid: u(4)) ?? 999)) \(Int(c.turnTop(uid: u(8)) ?? 999)) \(Int(c.turnTop(uid: u(9)) ?? 999)) \(Int(c.turnTop(uid: u(21)) ?? 999)) notice=\(r.jumpNotice ?? "none")")
        shot("phone-header-notice")
        c.scrollToTurn(uid: u(20)); c.settle(); await wait(0.3)
        r.jump(.previousMine); c.settle(); await wait(0.3); c.settle()
        report("from the middle, your previous lands on 16", at(16), "turn 16 top=\(Int(c.turnTop(uid: u(16)) ?? 999))")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.3)
        r.jump(.previousMine)
        report("your previous from the first turn says there is none", r.jumpNotice == "Nothing earlier from you", "notice=\(r.jumpNotice ?? "none")")

        // A choice in the picker shows that conversation.
        r.choose(conversation: FX.fixtureSessions[1])
        await until(15) { r.phase == .ready && r.whole && r.session == FX.fixtureSessions[1] }
        report("a choice in the picker shows that conversation by its id", r.session == FX.fixtureSessions[1] && r.turnCount > 0, "session=\(r.session ?? "none") turns=\(r.turnCount)")
        r.show(session: session)
        await until(15) { r.phase == .ready && r.whole && r.session == session && r.turnCount == FX.navigationTurns }

        // The star goes to the stand-in this app holds, and is not kept by the reader (there is none).
        let writer = r.writer as? FixtureReaderWriter
        let before = (await writer?.calls.count) ?? 0
        await r.toggleStar()
        let calls = (await writer?.calls) ?? []
        let body = calls.last?.json as? [String: String]
        report("the star posts {op: star, conv} to the stars route and the conversation is starred", writer != nil && calls.count == before + 1 && calls.last?.route == "stars" && body == ["op": "star", "conv": session] && r.isStarred,
               "calls=\(calls.count - before) body=\(body.map { "\($0)" } ?? "none") starred=\(r.isStarred)")
        c.scrollToTurn(uid: u(8)); c.settle(); await wait(0.4)
        shot("phone-header-starred")
        await r.toggleStar()
        let last = (await writer?.calls)?.last?.json as? [String: String]
        report("the star again posts the unstar", last == ["op": "unstar", "conv": session] && !r.isStarred, "starred=\(r.isStarred)")

        // The page's header (slice Q4): folded at a phone's width until the chevron is pressed; this app follows no agent and has no reader page.
        // Read off the screen: the taller the header, the shorter the text under it.
        let unchosen = r.headerChoice.open == nil
        await wait(0.5)
        let asShipped = c.container.frame.height
        r.headerChoice.choose(false)
        await wait(0.5)
        let folded = c.container.frame.height
        r.headerChoice.choose(true)
        await wait(0.5)
        shot("phone-header-open")
        let opened = c.container.frame.height
        report("at a phone's width the header is folded until the chevron is pressed", unchosen && abs(asShipped - folded) < 1 && folded > opened + 20,
               "unchosen=\(unchosen) textHeight=\(Int(asShipped)) folded=\(Int(folded)) open=\(Int(opened))")
        let pills = HeaderRules.pills(r.headerPillState).map(\.label)
        report("the open header has the page's pills, without Follow Herdr or Copy on select on a touch screen",
               pills.first == "Your previous" && !pills.contains("Follow Herdr") && !pills.contains("Copy on select"), "pills=\(pills)")
        report("the web tabs are off where there is no reader page", !r.canOpen(tab: .allTasks), "tabs=\(r.headerTabs.map(\.label))")
        r.headerChoice.choose(nil)
    }
}
