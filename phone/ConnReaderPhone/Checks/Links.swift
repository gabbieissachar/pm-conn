// Slice C5's steps on the phone: a pane label and a session id in a reply are links that open that conversation, a key is a link to the reply that asked
// it, and the same words in a code box, a command and a path are not. Copy on select is Mac only (a touch screen has no mouse selection), so it has no step.
import SwiftUI
import UIKit

extension PhoneCheck {
    func linksSteps() async {
        let r = store.reader, c = r.controller
        let src = FakeReaderData.linksSession, target = FakeReaderData.linksTarget
        func u(_ n: Int) -> String { FakeReaderData.uid(src, n) }
        func sessionLinks(_ id: String, turn n: Int) -> Int { c.linkCount(prefix: "conn-reader:turn?a=session&v=\(id)", inTurn: u(n)) }
        r.show(session: src)
        await until(15) { r.phase == .ready && r.whole && r.session == src && r.turnCount == 10 }
        c.settle(); await wait(0.5)
        report("a pane label in prose and a code span that is only a label, and a session id, are links to that conversation",
               sessionLinks(target, turn: 0) == 2 && sessionLinks(target, turn: 1) == 1, "label links=\(sessionLinks(target, turn: 0)) id links=\(sessionLinks(target, turn: 1))")
        report("a label the list does not have, the reply's own label, a code block, a command and a path are not links",
               sessionLinks(FakeReaderData.linksLate, turn: 0) == 0 && sessionLinks(src, turn: 0) == 0 && sessionLinks(target, turn: 4) == 0,
               "late=\(sessionLinks(FakeReaderData.linksLate, turn: 0)) own=\(sessionLinks(src, turn: 0)) code/command/path=\(sessionLinks(target, turn: 4))")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        shot("phone-links-labels")
        // A tap on a session link shows that conversation (this app wires it to its one reader).
        let sessionURL = "conn-reader:turn?a=session&v=\(target)"
        let tapped = c.activate(link: sessionURL, atOffset: c.offset(ofLink: sessionURL, inTurn: u(0)) ?? 0)
        await until(15) { r.phase == .ready && r.whole && r.session == target }
        report("a tap on a session link shows that conversation", tapped && r.session == target && r.title == FakeReaderData.linksTargetLabel, "session=\(r.session ?? "none") title=\(r.title)")
        r.show(session: src)
        await until(15) { r.phase == .ready && r.whole && r.session == src && r.turnCount == 10 }
        c.settle(); await wait(0.4)
        // A key link scrolls to the reply that asked the key.
        let ask = FakeReaderData.linksAskTurn(), keyURL = "conn-reader:turn?a=key&v=\(ask)"
        let keyLinks = c.linkCount(prefix: "conn-reader:turn?a=key", inTurn: u(3))
        c.scrollToBottom(); c.settle(); await wait(0.5); c.settle()
        let far = c.turnTop(uid: ask) ?? .nan
        let keyTapped = c.activate(link: keyURL, atOffset: c.offset(ofLink: keyURL, inTurn: u(3)) ?? 0)
        c.settle(); await wait(0.5); c.settle()
        let near = c.turnTop(uid: ask) ?? .nan
        report("a key the reply names is a link, and a tap on it scrolls to the reply that asked it", keyLinks == 2 && keyTapped && !r.pinMissed && abs(near - 8) < 6 && far < -50,
               "key links=\(keyLinks) the asking turn's top was \(Int(far)) pt, now \(Int(near)) pt")
        shot("phone-links-keys")
    }
}
